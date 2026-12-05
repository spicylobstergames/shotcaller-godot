@tool
extends Control

# =============================================================================
# Map editor dock (addons/map_editor/editor_dock.gd)
# =============================================================================
# Thin UI shell for the map editor plugin: scaffold/validate buttons, the
# lane-drawing mode toggle, the building-placement palette, the tile-painting
# LAYER picker (which TileMapLayer a click paints, listed in the map's own draw
# order) with its Move up / Move down reorder buttons, and a log. ALL logic
# lives in map_scaffold.gd, map_validator.gd, lane_logic.gd, building_logic.gd,
# and tile_brush_logic.gd, which are editor-free and covered by the headless
# unit suite (tests/unit/ test_map_editor.gd, test_lane_logic.gd,
# test_building_logic.gd, test_tile_brush_logic.gd, test_map_loader.gd,
# test_mirror_tiles.gd). This file is only ever loaded by the Godot editor
# (plugin.cfg), never at game runtime.
#
# It is the Godot-editor twin of the runtime editor's tool panel
# (map/editor/editor_ui.gd): same tools, same pickers, same wording, so an
# author who learns one learns both. The tile picker is the SAME control in
# both (tile_picker.gd, in this folder), so "same picker" is structural rather
# than a convention to keep up. The dock owns no decision logic on purpose
# — the reorder in particular is the plugin's job, because only an EditorPlugin
# has EditorUndoRedoManager and a reorder is one undo action.
# =============================================================================

signal lane_mode_requested(active: bool)
signal new_lane_requested
signal building_mode_requested(active: bool)
signal tile_mode_requested(active: bool)
# The reorder buttons only REPORT the request (delta -1 up / +1 down). The node
# move and its undo action live in map_editor_plugin.gd; a Control in a dock has
# no get_undo_redo(), so a dock-side move would be an un-undoable edit.
signal layer_move_requested(delta: int)

const Scaffold := preload("res://addons/map_editor/map_scaffold.gd")
const Validator := preload("res://addons/map_editor/map_validator.gd")
const BuildingLogic := preload("res://addons/map_editor/building_logic.gd")
const TileBrush := preload("res://addons/map_editor/tile_brush_logic.gd")
const TilePicker := preload("res://addons/map_editor/tile_picker.gd")

var _log: RichTextLabel
var _save_dialog: FileDialog
var _lane_mode_button: Button
var _building_mode_button: Button
var _scene_option: OptionButton
var _team_option: OptionButton
var _tile_mode_button: Button
var _layer_option: OptionButton
var _move_up_button: Button
var _move_down_button: Button
var _tile_option: TilePicker
var _block_option: OptionButton
var _block_values: Array[int] = []
# TileBrush.paintable_layers() of the currently edited scene, in the map's own
# draw order: {"path", "name", "kind"}. The layer dropdown mirrors it 1:1, so
# what the author sees IS the map's draw order — including any order they
# reordered to. It is a snapshot, always rebuilt together with the dropdown
# (refresh_tile_picker), so the dropdown and this list can never disagree.
var _picker_layers: Array[Dictionary] = []
# The `tiles/ground` container this dock is currently watching for child-order
# changes (see _watch_ground_order). Null when the edited scene has no such node.
var _ground_watch: Node = null
# The last "these Move buttons are disabled because…" note this dock logged, so the
# same state is only reported once (_report_move_refusal).
var _last_move_note := ""
# The last "this layer has no tiles because no tile set is named after it" note,
# deduplicated the same way (_report_palette_note).
var _last_palette_note := ""


# A different edited scene is a new STATE. Both notes are deduplicated by their
# TEXT, so a scene whose layer has the same name as the previous scene's would
# reproduce a byte-identical note and never be explained again — the silent-control
# case the notes exist to prevent. The plugin drops these memories whenever it
# rebinds the picker to another scene root.
func forget_refusal_notes() -> void:
	_last_move_note = ""
	_last_palette_note = ""


func _ready() -> void:
	custom_minimum_size = Vector2(240, 160)

	var box := VBoxContainer.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(box)

	var new_button := Button.new()
	new_button.text = "New map scene..."
	new_button.pressed.connect(_on_new_map_pressed)
	box.add_child(new_button)

	var validate_button := Button.new()
	validate_button.text = "Validate open map"
	validate_button.pressed.connect(_on_validate_pressed)
	box.add_child(validate_button)

	_lane_mode_button = Button.new()
	_lane_mode_button.text = "Draw lanes"
	_lane_mode_button.toggle_mode = true
	_lane_mode_button.toggled.connect(func(active: bool): lane_mode_requested.emit(active))
	_lane_mode_button.tooltip_text = "Left-click on the map to add snapped points to the selected lane. Escape exits."
	box.add_child(_lane_mode_button)

	var new_lane_button := Button.new()
	new_lane_button.text = "New lane"
	new_lane_button.pressed.connect(func(): new_lane_requested.emit())
	box.add_child(new_lane_button)

	# --- Building placement (Phase 3): palette + team, then click to place ---
	_building_mode_button = Button.new()
	_building_mode_button.text = "Place buildings"
	_building_mode_button.toggle_mode = true
	_building_mode_button.toggled.connect(func(active: bool): building_mode_requested.emit(active))
	_building_mode_button.tooltip_text = "Left-click on the map to place the selected building under the selected team. Escape exits."
	box.add_child(_building_mode_button)

	_scene_option = OptionButton.new()
	var scenes := BuildingLogic.list_building_scenes()
	if scenes.is_empty():
		_scene_option.disabled = true
		_scene_option.text = "no building scenes"
	else:
		for scene_path in scenes:
			_scene_option.add_item(BuildingLogic.building_base_name(scene_path))
		_scene_option.select(0)  # selected defaults to -1 until told otherwise
	_scene_option.tooltip_text = "Building scene to place (unit/buildings/*.tscn)"
	box.add_child(_scene_option)

	_team_option = OptionButton.new()
	for team in BuildingLogic.TEAM_DIRECTORIES:
		_team_option.add_item(team)
	_team_option.add_item("neutral")
	_team_option.select(0)
	_team_option.tooltip_text = "Team metadata for the placement: blue/red (placed under buildings/<team>) or neutral (hosted under an existing team directory; castle/barrack/tower cannot be neutral)"
	box.add_child(_team_option)

	# --- Tile painting (Phase 4): layer + tile, then click to paint ----------
	_tile_mode_button = Button.new()
	_tile_mode_button.text = "Paint tiles"
	_tile_mode_button.toggle_mode = true
	_tile_mode_button.toggled.connect(func(active: bool): tile_mode_requested.emit(active))
	_tile_mode_button.tooltip_text = "Left-click paints the selected tile, right-click erases, drag works. Escape exits."
	box.add_child(_tile_mode_button)

	# Which layer the clicks paint, listed IN THE MAP'S OWN DRAW ORDER: Godot
	# draws a container's children in tree order, so node order *is* the map's
	# look, and the dropdown is that order 1:1. This replaced the old fixed
	# ground/walls/trees brush trio — a new map now scaffolds one ground layer
	# per texture (Ground, Grass, Grass Dark, Mud, Brick Old, Brick, Brick
	# Square, Water — all sharing the shipping maps' one ground TileSet), and
	# which one a click lands on is the author's choice, not a hard-coded trio.
	# Item text is the layer NAME; the item metadata holds the layer's node path
	# (the identity the paint path resolves), because names repeat across
	# containers and indexes move when the layers are reordered.
	_layer_option = OptionButton.new()
	_layer_option.tooltip_text = ("Which TileMapLayer the clicks paint, listed in the map's "
			+ "draw order: the tiles/ground layers (a new map starts with Ground, Grass, "
			+ "Grass Dark, Mud, Brick Old, Brick, Brick Square, Water — all sharing one "
			+ "ground TileSet), then Walls, then Trees.")
	box.add_child(_layer_option)
	_layer_option.item_selected.connect(func(_index: int): refresh_tile_picker())

	# Reorder the selected GROUND layer. Move up / Move down are the ONLY
	# structural edit offered: layers are not added or removed here. Godot draws
	# a container's children in tree order and PackedScene.pack() saves that
	# order, so a reorder changes the map's look AND survives a save — no extra
	# "apply" step. Walls and Trees are deliberately not movable: gameplay reads
	# them by name (base_map.gd @onready, navigation.gd jump points), so their
	# relative draw order (trees over walls) is part of the map contract.
	# Both buttons grey out when a move would do nothing — see
	# _update_layer_move_buttons.
	var move_row := HBoxContainer.new()
	move_row.name = "LayerMoveRow"
	box.add_child(move_row)
	_move_up_button = Button.new()
	_move_up_button.text = "Move up"
	# Godot draws a container's children in order, so an earlier slot draws
	# BEHIND the layers that now come after it. Same meaning as the runtime
	# editor's "Move layer up"/"Move layer down"; the labels are shorter here
	# because this is a narrow side dock, not a full-screen tool panel.
	_move_up_button.tooltip_text = ("Draw this ground layer one slot earlier in tiles/ground: it ends up "
			+ "behind the layers it used to cover. One Ctrl+Z step, and the order is saved "
			+ "with the map. Walls and Trees are gameplay contract layers and never move; "
			+ "the first ground layer has nothing above it.")
	move_row.add_child(_move_up_button)
	_move_up_button.pressed.connect(_request_layer_move.bind(-1))
	_move_down_button = Button.new()
	_move_down_button.text = "Move down"
	_move_down_button.tooltip_text = ("Draw this ground layer one slot later in tiles/ground, over "
			+ "the layers before it. One undo step, and the order is saved with the map. The "
			+ "last ground layer has nothing below it.")
	move_row.add_child(_move_down_button)
	_move_down_button.pressed.connect(_request_layer_move.bind(1))
	_update_layer_move_buttons()

	_block_option = OptionButton.new()
	_block_option.tooltip_text = "How many cells one click covers. The full-tile size (largest) keeps the whole 64px tile painted; smaller sizes paint detail."
	box.add_child(_block_option)

	_tile_option = TilePicker.new()
	_tile_option.tooltip_text = ("Tile to paint — (source, atlas) pairs of the selected layer's TileSet. "
			+ "For walls, the source picks the team (0 = blue). Click opens the picker: a preview "
			+ "grid three tiles wide, so a whole texture shows at once.")
	box.add_child(_tile_option)
	refresh_tile_picker()

	_log = RichTextLabel.new()
	_log.bbcode_enabled = false
	_log.fit_content = true
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_child(_log)

	_save_dialog = FileDialog.new()
	_save_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_save_dialog.access = FileDialog.ACCESS_RESOURCES
	_save_dialog.filters = PackedStringArray(["*.tscn ; Godot scene"])
	_save_dialog.current_dir = "res://map/maps"
	_save_dialog.file_selected.connect(_on_save_path_chosen)
	# A Window (FileDialog) must live directly under the root viewport for
	# popup() to work; parenting it to this dock Control makes popup() fail
	# ("attempting to parent and popup a dialog that already has a parent").
	get_tree().root.add_child.call_deferred(_save_dialog)


func _exit_tree() -> void:
	if _save_dialog != null and is_instance_valid(_save_dialog):
		_save_dialog.queue_free()
		_save_dialog = null


# Called by the plugin when lane mode changes outside the button (Escape),
# so the toggle stays in sync without re-emitting the signal.
func set_lane_mode_active(active: bool) -> void:
	if _lane_mode_button != null:
		_lane_mode_button.set_pressed_no_signal(active)


# Same sync contract as set_lane_mode_active, for the placement toggle.
func set_building_mode_active(active: bool) -> void:
	if _building_mode_button != null:
		_building_mode_button.set_pressed_no_signal(active)


# Same sync contract as set_lane_mode_active, for the tile-painting toggle.
func set_tile_mode_active(active: bool) -> void:
	if _tile_mode_button != null:
		_tile_mode_button.set_pressed_no_signal(active)


# The selected layer's node path under the edited scene root ("tiles/ground/
# Grass"), or "" when nothing is selected. The PATH — not the name, not the
# index — is the identity the paint path and the reorder both resolve: names
# repeat across containers (tiles/ground/Ground vs tiles/walls/… ), and the
# whole point of the move buttons is that indexes change. Read off the item
# metadata, the way selected_building_scene() reads its scene path.
func selected_layer_path() -> String:
	if _layer_option == null or _layer_option.selected < 0 \
			or _layer_option.selected >= _layer_option.item_count:
		return ""
	var metadata = _layer_option.get_item_metadata(_layer_option.selected)
	return metadata if metadata is String else ""


# The selected layer's KIND from its pick entry: "ground"/"walls"/"trees" (""
# when nothing is selected). kind is what the walls guard, the log lines and the
# move rules branch on; re-deriving it from the layer's name would break the
# moment a map has a ground layer whose name says otherwise, and
# paintable_layers() already decided it from the tree.
func selected_layer_kind() -> String:
	var index := _selected_layer_index()
	if index < 0:
		return ""
	return String(_picker_layers[index]["kind"])


# The pick entry the dropdown is sitting on, looked up BY PATH instead of by
# index. A reorder rewrites the order, and a scene switch can drop an entry, so
# the dropdown's index is only trustworthy while it matches a path this list
# still has; when it does not, the honest answer is "nothing selected" (the
# callers refuse) rather than silently painting the neighbouring layer.
func _selected_layer_index() -> int:
	var path := selected_layer_path()
	if path == "":
		return -1
	for i in _picker_layers.size():
		if _picker_layers[i]["path"] == path:
			return i
	return -1


# The selected tile as {source_id, atlas_coords} ({} when nothing picked).
func selected_tile() -> Dictionary:
	if _tile_option == null or _tile_option.selected < 0:
		return {}
	var tiles := _picker_tiles()
	if _tile_option.selected >= tiles.size():
		return {}
	return tiles[_tile_option.selected]


# How many cells one click covers (the dock's block choice).
func selected_block_cells() -> int:
	if _block_values.is_empty() or _block_option == null \
			or _block_option.selected < 0 or _block_option.selected >= _block_values.size():
		return 1
	return _block_values[_block_option.selected]


# True when the block choice is the largest (full-tile) size, whose strokes
# snap to whole 64px map tiles; smaller sizes anchor at the clicked cell.
func selected_block_is_full_tile() -> bool:
	return _block_values.is_empty() \
			or (_block_option != null and _block_option.selected >= _block_values.size() - 1)


# Watch the edited scene's `tiles/ground` container for child-ORDER changes, so
# the layer dropdown can follow a reorder this dock did not initiate. Why the
# signal and not a poll: EditorPlugin extends Resource, so it has no `_process`
# to poll from (probed on 4.7.2 — no `_process`/`_ready` in its method list), and
# `child_order_changed` is a real SIGNAL on Node there, not just the virtual
# method. It is emitted by move_child (so an editor-side Ctrl+Z of a Move lands
# here), by add_child/remove_child, and by a hand reorder in the Scene tree dock.
# Rebinding is idempotent: the same container keeps its one connection, and a
# closed scene's container is dropped as an invalid watch (its connection died
# with it).
func _watch_ground_order(map_root: Node) -> void:
	var container: Node = null
	if map_root != null:
		container = map_root.get_node_or_null(TileBrush.GROUND_CONTAINER)
	if _ground_watch != null and not is_instance_valid(_ground_watch):
		_ground_watch = null
	if container == _ground_watch:
		return
	if _ground_watch != null and _ground_watch.is_connected("child_order_changed", _on_ground_order_changed):
		_ground_watch.disconnect("child_order_changed", _on_ground_order_changed)
	_ground_watch = container
	if container != null and not container.is_connected("child_order_changed", _on_ground_order_changed):
		container.connect("child_order_changed", _on_ground_order_changed)


# The tree changed without this dock asking for it: the editor's Ctrl+Z / Ctrl+Y of
# a Move, a hand drag of the layer in the Scene tree dock, or a scene whose layers
# differ from the ones this dropdown still lists. Re-read the tree so the dropdown
# always shows the order the map will draw in, and re-grey the Move buttons against
# where the selected layer actually sits now. This is a read-only rebuild; it never
# moves a node, so it cannot re-trigger this handler.
func _on_ground_order_changed() -> void:
	refresh_tile_picker()


# Rebuild the LAYER picker from the edited scene, then the tile picker (with
# preview icons) and the block-size choices from the selected layer. Called by
# the plugin when tile mode turns on (the open scene may have changed) and when a
# scene opens, closes or switches under the dock, by a reorder (the list must show
# the order the move just produced), by the layer dropdown itself, and by the
# watched container's child_order_changed (see _watch_ground_order) — which is how
# an editor-side Ctrl+Z / Ctrl+Y of a Move, or a hand reorder in the Scene tree
# dock, reaches the dropdown. The selection is preserved by PATH when the rebuilt
# list still contains it — a scene switch or an undo that drops the layer is the
# only thing that resets it, and then the pickers honestly read "no layers"/"no
# tiles" and the plugin's paint path refuses.
func refresh_tile_picker() -> void:
	if _tile_option == null or _block_option == null or _layer_option == null:
		return
	var map_root := EditorInterface.get_edited_scene_root()
	_watch_ground_order(map_root)
	var keep_path := selected_layer_path()
	_picker_layers = TileBrush.paintable_layers(map_root)
	_layer_option.clear()
	if _picker_layers.is_empty():
		_layer_option.disabled = true
		# Placeholder with no metadata: selected_layer_path() then reads "", which
		# is the honest answer for "this scene has no paintable TileMapLayer".
		_layer_option.add_item("no layers")
	else:
		_layer_option.disabled = false
		for entry in _picker_layers:
			var item: int = _layer_option.item_count
			_layer_option.add_item(String(entry["name"]))
			_layer_option.set_item_metadata(item, entry["path"])
		var selection := 0  # default: the map's first (base) layer
		for i in _picker_layers.size():
			if _picker_layers[i]["path"] == keep_path:
				selection = i
				break
		_layer_option.select(selection)
	_update_layer_move_buttons()

	var layer := _picker_layer()
	_report_palette_note(layer)

	# Block sizes: powers of two up to the layer's full-tile cell count.
	_block_option.clear()
	_block_values = []
	var map_tile: int = 64
	if map_root != null:
		var exported = map_root.get("tile_size")
		if (exported is int or exported is float) and exported > 0:
			map_tile = int(exported)
	for n in TileBrush.block_options_for(TileBrush.cell_size_of(layer), map_tile):
		_block_values.append(n)
		if n == _block_values[-1] and n > 1:
			_block_option.add_item("%dx%d (full tile)" % [n, n])
		else:
			_block_option.add_item("%dx%d" % [n, n])
	_block_option.select(_block_values.size() - 1)  # default: the full tile

	# Tiles, one grid cell per tile with its preview icon.
	_tile_option.clear()
	var tiles := TileBrush.list_layer_tiles(map_root, layer, selected_layer_kind())
	if tiles.is_empty():
		_tile_option.disabled = true
		_tile_option.add_item("no tiles")
		return
	_tile_option.disabled = false
	for tile in tiles:
		# The preview belongs to the grid cell, so it rides in with the label:
		# one add per tile, and the picker keeps the two index-aligned.
		_tile_option.add_item("s%d %s" % [tile.source_id, tile.atlas_coords],
				TileBrush.tile_icon(layer.tile_set, tile.source_id, tile.atlas_coords,
						TilePicker.PICKER_ICON_PX))
	_tile_option.select(0)  # selected defaults to -1 until told otherwise


# The layer behind the layer/tile pickers, re-resolved from its PATH on demand
# so the pickers survive scene switches and reorders without stale indexes — a
# reorder is precisely the thing that makes indexes untrustworthy.
func _picker_layer() -> TileMapLayer:
	return TileBrush.layer_for_path(EditorInterface.get_edited_scene_root(), selected_layer_path())


# Move up / Move down are offered only when a move would do something: the
# selection must be a GROUND layer (Walls and Trees are contract layers gameplay
# reads by name, so their order is fixed) and it must not already sit at that
# end of the ground run. Ground layers are the FIRST entries of the pick list —
# TileBrush.paintable_layers puts them there — so counting them gives both ends.
func _update_layer_move_buttons() -> void:
	if _move_up_button == null or _move_down_button == null:
		return
	var index := _selected_layer_index()
	var movable := index >= 0 and String(_picker_layers[index]["kind"]) == "ground"
	var last_ground := -1
	for i in _picker_layers.size():
		if String(_picker_layers[i]["kind"]) != "ground":
			break  # walls and trees follow every ground layer
		last_ground = i
	_move_up_button.disabled = not movable or index <= 0
	_move_down_button.disabled = not movable or index >= last_ground
	_report_move_refusal()


# Say out loud what the greyed buttons mean: a disabled Godot Button never emits
# `pressed` from a click, so greying alone is all the author would see. Reported only
# when the state changes, and only once the log exists (_ready builds the pick list
# before it builds the log). The plugin's own refused-move lines still carry the
# "REFUSED:" prefix; these are explanations of a control that is disabled.
func _report_move_refusal() -> void:
	var note := TileBrush.move_refusal_note(_picker_layers, selected_layer_path())
	if note == _last_move_note:
		return
	_last_move_note = note
	if note != "" and _log != null:
		log_line(note)


# Say out loud why the tile picker reads "no tiles": a layer paints the tile set it
# is named after, so a ground layer whose name matches no tile set in its TileSet has
# an empty picker, and an empty dropdown explains nothing by itself. Called from
# refresh_tile_picker, so it covers the paths the author cannot reach any other way
# (a scene switch, an editor-side undo that changed the tree, a hand-added layer).
func _report_palette_note(layer: TileMapLayer) -> void:
	var note := TileBrush.palette_refusal_note(EditorInterface.get_edited_scene_root(), layer,
			selected_layer_kind())
	if note == _last_palette_note:
		return
	_last_palette_note = note
	if note != "" and _log != null:
		log_line(note)


# The buttons only ASK; the move and its undo action belong to the plugin
# (only an EditorPlugin has get_undo_redo()).
func _request_layer_move(delta: int) -> void:
	if selected_layer_path() == "":
		return
	layer_move_requested.emit(delta)



func _picker_tiles() -> Array[Dictionary]:
	return TileBrush.list_layer_tiles(EditorInterface.get_edited_scene_root(), _picker_layer(),
			selected_layer_kind())


# res:// path of the building scene the palette has selected ("" when empty).
func selected_building_scene() -> String:
	if _scene_option == null or _scene_option.selected < 0:
		return ""
	var scenes := BuildingLogic.list_building_scenes()
	if _scene_option.selected >= scenes.size():
		return ""
	return scenes[_scene_option.selected]


# Team metadata for placements: "blue"/"red" (placed under buildings/<team>)
# or "neutral" (the plugin hosts it under an existing team directory).
func selected_team() -> String:
	if _team_option == null or _team_option.selected < 0:
		return ""
	if _team_option.selected >= BuildingLogic.TEAM_DIRECTORIES.size():
		return "neutral"
	return BuildingLogic.TEAM_DIRECTORIES[_team_option.selected]


func _on_new_map_pressed() -> void:
	_save_dialog.popup_file_dialog()


func _on_save_path_chosen(path: String) -> void:
	if not path.ends_with(".tscn"):
		path += ".tscn"
	var err: int = Scaffold.new().write_map(path)
	if err != OK:
		log_line("FAILED: could not save %s (error %d)" % [path, err])
		return
	log_line("Created %s — paint tiles, move buildings, then Validate." % path)
	EditorInterface.open_scene_from_path(path)


func _on_validate_pressed() -> void:
	var root := EditorInterface.get_edited_scene_root()
	if root == null:
		log_line("No scene open.")
		return
	var problems: Array = Validator.new().validate(root)
	if problems.is_empty():
		log_line("OK: '%s' satisfies the map contract." % root.name)
		return
	var errors := problems.filter(func(p): return p.level == "error")
	log_line("'%s': %d error(s), %d warning(s)" % [root.name, errors.size(), problems.size() - errors.size()])
	for problem in problems:
		log_line("[%s] %s" % [problem.level.to_upper(), problem.message])


func log_line(line: String) -> void:
	_log.text += line + "\n"
