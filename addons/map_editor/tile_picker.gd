extends Button

# =============================================================================
# Shared tile picker (addons/map_editor/tile_picker.gd)
# =============================================================================
# The tile picker BOTH map editors show in Tiles mode. It replaces a plain
# OptionButton and keeps that control's API — clear / add_item / item_count /
# get_item_text / select / selected / disabled, plus the item_selected signal —
# so both hosts' selection code, and the tests that read the picker, read it the
# same way. What changed is the popup. An OptionButton's popup is a PopupMenu,
# and a PopupMenu is one item per row with no column layout of any kind, so a
# 47-tile texture ran 47 rows of 96px previews down past the bottom of the window
# and only the first handful was ever reachable. This control's popup is its own
# PopupPanel holding a GridContainer PICKER_COLUMNS wide, so every row of the
# popup answers for three tiles and one atlas fits on one screen.
#
# The grid cells are toggle Buttons: the tile's preview as its icon, its
# (source, atlas) label as its tooltip, and the picked one lit so the author can
# see which tile a click will paint. The face of the control shows the selected
# tile's label, exactly as the dropdown did, so the panel stays as short as it
# was (the preview belongs to the popup, not to the face).
#
# Selection semantics are the dropdown's, on purpose: select() is a state change
# and does NOT emit item_selected — the engine's OptionButton behaves that way
# (probed on 4.7.2) and both hosts rely on it, rebuilding their pick lists with
# refresh_tile_picker() rather than with a selection signal. A real click on a
# grid cell both selects and emits, and it is driven through the engine's own
# `toggled` path (BaseButton has no `press()` to call headless).
#
# The popup is the one transient, scrollable region in either editor: it exists
# only while the author is choosing, it closes on a pick, and nothing in the
# persistent tool panel scrolls — the log is still the only scrolling region
# there. See DECISIONS.md D21.
# =============================================================================

const PICKER_COLUMNS := 3
const PICKER_ICON_PX := 64
const CELL_GAP := 6
# A 47-tile texture is 16 rows of previews. The popup is capped so it stays
# inside a normal window and the rest of the atlas scrolls inside the popup.
const POPUP_MAX_HEIGHT := 320.0
# PopupPanel's own panel stylebox padding, measured on 4.7.2 by reset_size().
const POPUP_PADDING := 8.0

signal item_selected(index: int)

# One entry per offered tile: {"text": String, "icon": Texture2D}. _items and the
# grid cells are index-aligned, so an index means the same tile in both.
var _items: Array[Dictionary] = []
var _cells: Array[Button] = []
var _selected := -1

var _popup: PopupPanel = null
var _scroller: ScrollContainer = null
var _grid: GridContainer = null

var item_count: int:
	get = _get_item_count

var selected: int:
	get = _get_selected


func _ready() -> void:
	_ensure_popup()
	if not pressed.is_connected(_open_popup):
		pressed.connect(_open_popup)
	_show_selection()


# Built on demand rather than only in _ready(): both hosts fill their pickers
# through refresh_tile_picker(), and a refresh has to work whether or not this
# control has reached the tree yet.
func _ensure_popup() -> void:
	if _popup != null and is_instance_valid(_popup) and _grid != null:
		return
	_popup = PopupPanel.new()
	_popup.name = "TilePickerPopup"
	add_child(_popup)
	_scroller = ScrollContainer.new()
	_scroller.name = "TilePickerScroll"
	# Vertical only: the grid is a fixed PICKER_COLUMNS wide, so it never needs a
	# horizontal bar, and one would steal width from the previews. A ScrollContainer
	# asks for no height of its own (measured 4.7.2: its minimum size is (content,
	# 0)), which is what lets the cap below decide the popup's height.
	_scroller.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	_scroller.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_popup.add_child(_scroller)
	_grid = GridContainer.new()
	_grid.name = "TilePickerGrid"
	_grid.columns = PICKER_COLUMNS
	# 4.7.2 reads GridContainer's spacing from h_separation/v_separation; a
	# "separation" override is stored and never consulted (measured: the minimum
	# size does not move when only that name is overridden).
	_grid.add_theme_constant_override("h_separation", CELL_GAP)
	_grid.add_theme_constant_override("v_separation", CELL_GAP)
	_scroller.add_child(_grid)


# Cells are appended one tile at a time, which is how both hosts fill a picker
# (clear(), then add_item() per tile), and keeps _items and _cells aligned.
func _append_cell(text: String, icon: Texture2D) -> void:
	_ensure_popup()
	var cell := Button.new()
	cell.name = "Tile%d" % _cells.size()
	cell.icon = icon
	# A preview carries its own meaning, so its label lives in the tooltip; a
	# placeholder with nothing to show ("no tiles") says it in its own text.
	cell.text = "" if icon != null else text
	cell.custom_minimum_size = Vector2(PICKER_ICON_PX, PICKER_ICON_PX)
	cell.expand_icon = true
	cell.toggle_mode = true
	cell.tooltip_text = text
	cell.toggled.connect(_on_cell_toggled.bind(_cells.size()))
	_grid.add_child(cell)
	_cells.append(cell)


func add_item(text: String, icon: Texture2D = null) -> void:
	_items.append({"text": text, "icon": icon})
	_append_cell(text, icon)
	# Nothing picked yet: keep the face readable. Both hosts clear(), then add
	# one item per tile, then select() — and the empty case adds exactly one
	# placeholder ("no tiles") and never selects, so without this the disabled
	# picker's face would read blank instead of saying what it has.
	if _selected < 0:
		_show_selection()


func clear() -> void:
	_ensure_popup()
	_popup.hide()
	_items.clear()
	for cell in _cells:
		_grid.remove_child(cell)
		cell.free()
	_cells.clear()
	_selected = -1
	_show_selection()


func get_item_text(index: int) -> String:
	if index < 0 or index >= _items.size():
		return ""
	return String(_items[index]["text"])


# A state change, not a click: no item_selected, same as the dropdown this
# replaces. The lit cell moves, the face re-reads, the pick path is unchanged.
func select(index: int) -> void:
	_selected = index
	_sync_cells()
	_show_selection()


func _get_item_count() -> int:
	return _items.size()


func _get_selected() -> int:
	return _selected


# The engine's own click path on a toggle Button. Clicking the cell that is
# already lit would unlight it, which would leave the author looking at a picker
# with no tile picked: that click is re-lit in silence and nothing changes.
func _on_cell_toggled(is_on: bool, index: int) -> void:
	if not is_on:
		if index < _cells.size():
			_cells[index].set_pressed_no_signal(true)
		return
	select(index)
	if _popup != null and is_instance_valid(_popup):
		_popup.hide()
	item_selected.emit(index)


func _sync_cells() -> void:
	for i in _cells.size():
		# set_pressed_no_signal so lighting the picked cell cannot emit a
		# toggled() that reads as a click on another tile.
		_cells[i].set_pressed_no_signal(i == _selected)


func _show_selection() -> void:
	if _selected >= 0 and _selected < _items.size():
		text = String(_items[_selected]["text"])
	else:
		text = "" if _items.is_empty() else String(_items[0]["text"])


# Open the grid under the face, sized to what it holds and capped to what the
# window has, so a 16-row atlas is scrolled inside the popup instead of running
# off the bottom of the screen.
func _open_popup() -> void:
	_ensure_popup()
	if _items.is_empty():
		return
	_sync_cells()
	var grid_min: Vector2 = _grid.get_combined_minimum_size()
	var available: Vector2 = get_viewport_rect().size
	var height := minf(grid_min.y, minf(POPUP_MAX_HEIGHT, available.y - POPUP_PADDING * 2.0))
	_scroller.custom_minimum_size = Vector2(grid_min.x, height)
	_popup.reset_size()
	var size := Vector2(_popup.size)
	size.x = minf(size.x, available.x - POPUP_PADDING)
	size.y = minf(size.y, available.y - POPUP_PADDING)
	# The face's real height, not its minimum: a Button's minimum size is not yet
	# carrying its text when the popup is asked for (measured 4.7.2: (8, 8) before
	# the frame sorts), and opening the grid over the control it belongs to is the
	# one layout mistake an author would feel immediately.
	var pos := global_position + Vector2(0.0, size.y)
	pos.x = clampf(pos.x, POPUP_PADDING, maxf(POPUP_PADDING, available.x - size.x - POPUP_PADDING))
	pos.y = clampf(pos.y, POPUP_PADDING, maxf(POPUP_PADDING, available.y - size.y - POPUP_PADDING))
	# 4.7.2's PopupPanel has no post_popup()/popup_post(): Window.popup(rect) is
	# the non-exclusive open, and it is what takes the size just computed.
	_popup.popup(Rect2i(Vector2i(pos), Vector2i(size)))
