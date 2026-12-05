extends RefCounted

# =============================================================================
# Runtime editor tool tests (tests/unit/test_map_editor_tools.gd)
# =============================================================================
# Behavior tests for map/editor/map_editor.gd that unit-test its host logic
# headlessly by driving the real editor scene (the same shape the M4 scratch
# probe validated and the suite's asset test exercises): instantiate
# map_editor.tscn under the runner, switch modes through the ONE mode signal /
# the 1-4 key shortcuts, click through synthetic input events, and read back the
# edited scaffold — no awaits, so the sync unit harness accepts it, and no
# saves, so nothing touches user://maps.
#
# Coverage:
#   - Mode panel (M6): the four top-right buttons (labels "Lanes (1)"…
#     "Tiles (4)"), the single mode_requested signal, exclusive/one-lit button
#     states, per-mode tool-box visibility, keys 1-4 selecting modes, re-press
#     and Escape deselecting, the LineEdit/Ctrl guards on the digit keys, a tool
#     mode dropping on map install while Map mode survives, the boot mode, and
#     the UI contract that ONLY the log scrolls (no ScrollContainer anywhere).
#     The same states are ALSO driven through a real Button press
#     (Button.set_pressed, the engine's own click path): only that path fires
#     the previously lit button's toggled(false) before the clicked button's
#     toggled(true), which is how clicking a mode used to end with NO mode
#     selected and the left tool panel showing no tool box.
#   - Right-click move (M6, kind-scoped): Lanes mode drags lane points only and
#     Buildings mode drags buildings only — Lanes mode asserted by a building
#     press grabbing nothing, Buildings mode asserted by the grabbed thing never
#     being a lane (the scaffold puts its buildings on the lane, so a press on a
#     lane point may legitimately grab the building under it). Buildings are
#     picked by their SELECTION FOOTPRINT (collisions/select, the same data the
#     game click-selects with) rather than by node origin, so right-clicking a
#     building's visible body grabs it; a footprint grab keeps its grab offset on
#     the first motion, and a press that reaches nothing logs the distance
#     instead of refusing in silence. Drag math is the M5 one: 64px snap, one
#     undo action per drag, undo/redo round-trip, a no-motion grab leaves no
#     history entry (the windowed crash pull-request feedback), and the dragged
#     lane shows in the overlay.
#   - "Mirror paint" toggle (M5): on = a stroke writes its mirrored twin cells
#     (M3 contract), off = only where clicked (asymmetric maps authorable).
#     Asserted by cell VALUES and an erase->paint sequence, never by scaffold
#     cell counts, so the test cannot be flaked by scaffold paint overlap.
#   - Team colors: a New map's buildings show their team color (red structures
#     "red", neutrals "neutral", blue the shipped "default"), and installing a
#     map RE-DERIVES those animations from each building's saved `team` — sprite
#     overrides inside a building instance do not survive PackedScene.pack()
#     (pinned in test_map_editor.gd), so a reloaded map is recolored on install
#     the way the game recolors on Unit.setup_team.
# =============================================================================

const EditorScene = preload("res://map/editor/map_editor.tscn")
const EditorUI = preload("res://map/editor/editor_ui.gd")
const LaneLogic = preload("res://addons/map_editor/lane_logic.gd")
const Scaffold = preload("res://addons/map_editor/map_scaffold.gd")
const TileBrush = preload("res://addons/map_editor/tile_brush_logic.gd")
const TilePicker = preload("res://addons/map_editor/tile_picker.gd")


func run(harness) -> void:
	var editor: Node2D = (EditorScene as PackedScene).instantiate()
	harness.add_child(editor)
	_test_boot(harness, editor)
	if _booted(harness, editor):
		_test_mode_panel(harness, editor)
		_test_mirror_toggle(harness, editor)
		_test_layer_reorder(harness, editor)
		_test_layer_tile_sets(harness, editor)
		_test_tile_picker_grid(harness, editor)
		_test_move_building(harness, editor)
		_test_move_lane_point(harness, editor)
		_test_move_wiring(harness, editor)
		_test_mode_button_press(harness, editor)
		_test_building_footprint_pick(harness, editor)
		_test_building_team_colors(harness, editor)
	editor.free()


func _booted(harness, editor) -> bool:
	return editor != null and editor.map_root != null


# ---------------------------------------------------------------------------
# Boot: Map mode is lit, the tool panel + mode panel are built as contracted,
# the log is the only scrolling region, and a new map keeps Map mode.
# ---------------------------------------------------------------------------

func _test_boot(harness, editor) -> void:
	var ui = ui_of(editor)
	harness.check(editor.map_root == null, "the editor boots with no map")
	harness.check(ui != null, "the editor's tool panel exists")
	if ui == null:
		return

	# M6 acceptance: boot state is Map mode (3), so the file controls are what
	# the author sees first.
	harness.check(editor.mode == "map", "the editor boots into Map mode (3)")
	harness.check(_lit(ui) == ["map"], "only the Map (3) button is lit at boot")
	harness.check(_visible_tools(ui) == ["map"], "only Map mode's controls are shown at boot")

	# The UI contract: a top-right ModePanel row, a left ToolPanel, no
	# ScrollContainer anywhere in the panels, and the log carrying the only
	# scrollbar there.
	var mode_panel = ui.get_node_or_null("ModePanel/ModeButtons")
	harness.check(mode_panel != null, "the top-right ModePanel holds a ModeButtons row")
	if mode_panel == null:
		return
	harness.check(ui.get_node_or_null("ToolPanel/Tools") != null,
			"the left ToolPanel holds its Tools box directly (no scroll box)")
	var scrollers: Array[Node] = []
	_collect_scroll_containers(ui, scrollers)
	harness.check(scrollers.is_empty(),
			"no ScrollContainer in either panel: the log is the only scrolling region (a picker popup is its own window)")
	harness.check(_log_contract_ok(ui),
			"the log expands, follows, stops the mouse and scrolls its own overflow")
	harness.check(_panels_stop_mouse(ui),
			"both panels swallow clicks while the full-screen UI layer ignores them (camera policy)")
	harness.check(_anchored_top_right(ui), "the ModePanel is anchored to the top-right corner")
	harness.check(_always_visible(ui), "Undo/Redo and the log are visible in Map mode")

	# Button wording + the key mapping the wording promises: "Lanes (1)" is
	# KEY_1, "Buildings (2)" is KEY_2, and so on.
	var digit_of := {"lane": "1", "building": "2", "map": "3", "tile": "4"}
	var key_of := {"lane": KEY_1, "building": KEY_2, "map": KEY_3, "tile": KEY_4}
	var labels_ok := true
	for mode_name in EditorUI.MODE_LABELS:
		var button: Button = ui._mode_buttons[mode_name]
		if button.text != EditorUI.MODE_LABELS[mode_name]:
			labels_ok = false
		if not button.text.contains("(%s)" % digit_of[mode_name]):
			labels_ok = false
		if EditorUI.MODE_KEYS[key_of[mode_name]] != mode_name:
			labels_ok = false
		if button.toggle_mode == false or button.button_group == null:
			labels_ok = false
	harness.check(labels_ok,
			"the mode buttons read Lanes (1) / Buildings (2) / Map (3) / Tiles (4) and are "
			+ "grouped toggles keyed 1-4")

	# The mechanism behind "re-pressing the active mode deselects" and "exactly
	# one lit": one shared ButtonGroup, and it permits unpressing.
	var group_ok := true
	var group: ButtonGroup = null
	for mode_name in EditorUI.MODE_LABELS:
		var mode_button: Button = ui._mode_buttons[mode_name]
		if group == null:
			group = mode_button.button_group
		if group == null or mode_button.button_group != group:
			group_ok = false
		elif not group.allow_unpress:
			group_ok = false
	harness.check(group_ok,
			"the mode buttons share one ButtonGroup with allow_unpress (a re-press deselects)")

	if editor.map_root != null:
		return
	ui.new_map_requested.emit()
	harness.check(editor.map_root != null, "New map installs a scaffold to edit")
	if editor.map_root == null:
		return
	# M6 acceptance: creating/opening a map keeps Map mode; only TOOL modes drop.
	harness.check(editor.mode == "map", "creating a map keeps Map mode active")
	harness.check(_lit(ui) == ["map"], "the Map (3) button stays lit after a map install")
	# Mirror defaults ON: a fresh session keeps the M3 twin-cell contract, and
	# the author opts OUT per map when they want asymmetry.
	harness.check(ui.mirror_enabled() == true,
			"Mirror paint defaults to on (M3 twin-cell contract)")


# ---------------------------------------------------------------------------
# Mode panel: one signal, exclusive buttons, per-mode tool boxes, keys 1-4
# ---------------------------------------------------------------------------

func _test_mode_panel(harness, editor) -> void:
	var ui = ui_of(editor)

	editor._set_mode("")
	harness.check(editor.mode == "", "the mode test block starts from no tool mode")
	harness.check(_lit(ui).is_empty(), "no mode button is lit with no tool mode")
	harness.check(_visible_tools(ui).is_empty(), "no mode's controls are shown with no tool mode")
	harness.check(_always_visible(ui), "Undo/Redo and the log stay visible after deselecting")

	ui.mode_requested.emit("lane")
	harness.check(editor.mode == "lane", "the mode signal selects Lanes mode")
	harness.check(_lit(ui) == ["lane"], "exactly the Lanes (1) button is lit")
	harness.check(_visible_tools(ui) == ["lane"], "only LaneTools is visible in Lanes mode")
	harness.check(_always_visible(ui), "Undo/Redo and the log stay visible in Lanes mode")
	harness.check(ui.selected_lane_name() != "",
			"the lane dropdown still reports its selection (hidden is not cleared)")

	ui.mode_requested.emit("tile")
	harness.check(editor.mode == "tile", "the mode signal switches to Tiles mode")
	harness.check(_lit(ui) == ["tile"], "switching modes turns the previous button off")
	harness.check(not ui._mode_tools["lane"].visible, "LaneTools is hidden once Lanes mode is left")
	harness.check(ui._mode_tools["tile"].visible, "TileTools is visible in Tiles mode")
	# The pickers stay ALIVE across mode switches (only visibility toggles).
	harness.check(ui.selected_lane_name() != "",
			"the lane picked in Lanes mode survives the switch (building placement needs it)")
	harness.check(ui.selected_layer_path() != "", "the layer picker stays alive while TileTools hides")

	# An active TOOL mode drops on a map install; Map mode is the exception.
	ui.new_map_requested.emit()
	harness.check(editor.mode == "", "an active tool mode drops on map install")
	harness.check(_lit(ui).is_empty(), "no button is lit after a tool mode drops")
	editor._set_mode("map")
	harness.check(_visible_tools(ui) == ["map"], "Map mode's file controls come back")

	# Keyboard: 1-4 select the matching mode, 3 being the UI-only Map mode.
	var key_pairs: Array[Array] = [[KEY_1, "lane"], [KEY_2, "building"], [KEY_3, "map"],
			[KEY_4, "tile"]]
	for pair in key_pairs:
		editor._unhandled_input(_key(pair[0]))
		harness.check(editor.mode == pair[1], "key %s selects %s mode" % [pair[0], pair[1]])
		harness.check(_lit(ui) == [pair[1]], "key %s lights exactly one button" % pair[0])
		harness.check(_visible_tools(ui) == [pair[1]], "key %s shows exactly that mode's box" % pair[0])

	# Re-pressing the active mode's key deselects back to no tool.
	editor._unhandled_input(_key(KEY_4))
	harness.check(editor.mode == "", "re-pressing the active mode's key deselects")
	harness.check(_lit(ui).is_empty(), "deselecting turns every mode button off")
	harness.check(_visible_tools(ui).is_empty(), "deselecting hides every mode's controls")

	# Modifiers never select a mode.
	editor._unhandled_input(_key(KEY_2, true))
	harness.check(editor.mode == "", "Ctrl+2 does not select a mode")

	# The map name field must accept typed digits (acceptance #6 of the plan).
	var name_entry = ui._name_entry
	editor._set_mode("map")
	name_entry.text = "1234"
	name_entry.grab_focus()
	var focused = editor.get_viewport().gui_get_focus_owner()
	harness.check(focused == name_entry, "the map name field can hold keyboard focus")
	editor._unhandled_input(_key(KEY_1))
	editor._unhandled_input(_key(KEY_2))
	editor._unhandled_input(_key(KEY_3))
	editor._unhandled_input(_key(KEY_4))
	harness.check(editor.mode == "map", "typing digits in the name field does not switch modes")
	harness.check(name_entry.text == "1234", "the name field keeps the typed digits")
	name_entry.release_focus()

	# Escape exits any mode, including the UI-only Map mode.
	editor._unhandled_input(_key(KEY_1))
	editor._unhandled_input(_key(KEY_ESCAPE))
	harness.check(editor.mode == "", "Escape exits a mode")
	harness.check(_lit(ui).is_empty(), "Escape unlights every mode button")
	harness.check(_always_visible(ui), "Undo/Redo and the log are visible again after Escape")


# ---------------------------------------------------------------------------
# Mirror toggle: painted cells and their twins, gated by the UI toggle
# ---------------------------------------------------------------------------

func _test_mirror_toggle(harness, editor) -> void:
	var map: Node = editor.map_root
	var ui = ui_of(editor)
	var ground: TileMapLayer = TileBrush.layer_for_path(map, "tiles/ground/Ground")
	harness.check(ground != null, "the map's base ground layer resolves through tiles/ground")
	if ground == null:
		return
	ui.mode_requested.emit("tile")
	harness.check(editor.mode == "tile", "Tiles mode is active for stroke tests")
	# Pick the BASE ground layer explicitly: this test is about mirror twins, not
	# about which layer a stroke lands on, and a scaffolded map now offers eight
	# ground layers to choose between.
	_select_layer(ui, "tiles/ground/Ground")
	harness.check(ui.selected_layer_path() == "tiles/ground/Ground",
			"the layer dropdown decides which layer the clicks paint")

	# A fixed off-center target on the 64px lane grid, expressed in the ground
	# layer's own space and projected to a viewport point — no dependency on
	# where the camera centered the view.
	var canvas: Transform2D = editor.get_viewport().get_canvas_transform()
	var local_target := Vector2(192, 256)
	var layer_xform := LaneLogic.viewport_to_node_xform(ground, canvas)
	var viewport_target: Vector2 = layer_xform * local_target

	# What the host paints: the default block option is the FULL TILE, i.e.
	# paint_cells_for_local over the map's tile size.
	var block_cells := TileBrush.paint_cells_for_local(ground, local_target,
			_map_tile_px(map))
	harness.check(block_cells.size() > 0, "the full-tile block covers cells to paint")
	var painted_source := int(ui.selected_tile().get("source_id", -1))
	harness.check(painted_source >= 0, "the tile picker offered a paintable tile")

	# --- mirror ON: stroke paints the clicked block AND its twins ---
	editor._paint_at(viewport_target, false)
	editor._commit_pending()
	var mirrored_ok := true
	for cell in block_cells:
		if ground.get_cell_source_id(cell) != painted_source:
			mirrored_ok = false
		var twin := TileBrush.mirrored_cell(cell, TileBrush.cell_size_of(ground),
				TileBrush.mirror_size_for(ground))
		if twin != cell and ground.get_cell_source_id(twin) != painted_source:
			mirrored_ok = false
	harness.check(mirrored_ok, "a mirror-on stroke paints its block and the mirrored twins")

	# --- erase with mirroring ON clears BOTH sides (proves cells are empty) ---
	editor._paint_at(viewport_target, true)
	editor._commit_pending()
	var erased := _all_cells_empty(ground, block_cells)
	harness.check(erased, "an erase stroke clears the block and its twins")

	# --- mirror OFF: only the clicked block paints; twins stay empty ---
	ui._mirror_toggle.button_pressed = false
	harness.check(not ui.mirror_enabled(), "the Mirror paint toggle is off when pressed off")
	editor._paint_at(viewport_target, false)
	editor._commit_pending()
	var only_clicked := true
	for cell in block_cells:
		if ground.get_cell_source_id(cell) != painted_source:
			only_clicked = false
		var twin := TileBrush.mirrored_cell(cell, TileBrush.cell_size_of(ground),
				TileBrush.mirror_size_for(ground))
		if twin != cell and ground.get_cell_source_id(twin) != -1:
			only_clicked = false
	harness.check(only_clicked, "a mirror-off stroke paints only where clicked (twins stay empty)")

	# One undo step reverts the asymmetric stroke back to the erased state;
	# redo reapplies it.
	editor.undo()
	var undone := true
	for cell in block_cells:
		var twin := TileBrush.mirrored_cell(cell, TileBrush.cell_size_of(ground),
				TileBrush.mirror_size_for(ground))
		if ground.get_cell_source_id(cell) != -1 or ground.get_cell_source_id(twin) != -1:
			undone = false
	harness.check(undone, "one undo reverts the whole mirror-off stroke")
	editor.redo()
	var redone := true
	for cell in block_cells:
		if ground.get_cell_source_id(cell) != painted_source:
			redone = false
	harness.check(redone, "redo reapplies the mirror-off stroke")
	editor.undo()  # leave the map clean for the move tests

	# --- Tiles mode keeps its own mouse contract: left paints, right ERASES
	# (M6 changed nothing here), and Escape exits.
	editor._handle_tile_input(_rclick(viewport_target, true))
	editor._commit_pending()
	var right_erases := true
	for cell in block_cells:
		if ground.get_cell_source_id(cell) != -1:
			right_erases = false
	harness.check(right_erases, "right-click still erases in Tiles mode")

	editor._unhandled_input(_key(KEY_ESCAPE))
	harness.check(editor.mode == "", "Escape exits tile mode")
	harness.check(editor._drag.is_empty(), "Tiles mode opens no move drag (no kind-scoped drag there)")


# ---------------------------------------------------------------------------
# Right-click move, Buildings mode: scaffold-preplaced buildings included
# ---------------------------------------------------------------------------

func _test_move_building(harness, editor) -> void:
	var map: Node = editor.map_root
	var ui = ui_of(editor)
	var castle = map.get_node_or_null("buildings/blue/castle")
	harness.check(castle != null, "the scaffold has a pre-placed castle to move")
	if castle == null:
		return
	var team: Node2D = castle.get_parent()
	var canvas: Transform2D = editor.get_viewport().get_canvas_transform()
	var viewport_pos: Vector2 = LaneLogic.viewport_to_node_xform(team, canvas) * castle.position
	var orig: Vector2 = castle.position

	harness.check(editor.mode == "", "the editor starts a fresh mode for the move tests")
	ui.mode_requested.emit("building")
	harness.check(editor.mode == "building", "Buildings mode selected through the mode panel")
	harness.check(_lit(ui) == ["building"], "the Buildings (2) button is lit")

	# The left-click placement handler is LEFT-only: the right button falls
	# through to the drag machinery instead of placing anything.
	editor._handle_building_input(_rclick(viewport_pos, true))
	harness.check(editor._drag.is_empty(), "the building place handler ignores the right button")

	editor._handle_drag_input(_rclick(viewport_pos, true), "building")
	harness.check(not editor._drag.is_empty(), "a right-press on a building grabs it for dragging")
	if editor._drag.is_empty():
		return
	harness.check(editor._drag.get("node") == castle, "the drag grabbed the castle")
	harness.check(editor._drag.get("orig") == orig, "the drag remembered the original position")

	var pushed := viewport_pos + Vector2(256, 128)
	editor._handle_drag_input(_motion(pushed, MOUSE_BUTTON_MASK_RIGHT), "building")
	var moved: Vector2 = castle.position
	harness.check(moved != orig, "dragging moves the building")
	harness.check(int(moved.x) % 64 == 0 and int(moved.y) % 64 == 0,
			"a moved building lands on the 64px grid (%s)" % moved)

	editor._handle_drag_input(_rclick(viewport_pos, false), "building")
	harness.check(editor._drag.is_empty(), "release closes the drag")
	harness.check(castle.position == moved, "the drag committed the dragged position")

	editor.undo()
	harness.check(castle.position == orig, "one undo restores the original building position")
	editor.redo()
	harness.check(castle.position == moved, "redo re-applies the moved position")
	editor.undo()  # leave the scaffold where we found it
	harness.check(castle.position == orig, "the scaffold is restored for the next test")

	# A motion the UI panel ate (release over the panel): the drag must end
	# rather than follow the cursor forever.
	editor._handle_drag_input(_rclick(viewport_pos, true), "building")
	editor._handle_drag_input(_motion(viewport_pos + Vector2(128, 0), MOUSE_BUTTON_MASK_LEFT),
			"building")
	harness.check(editor._drag.is_empty(), "a drag whose release was eaten by the panel commits")
	editor._handle_drag_input(_rclick(viewport_pos, false), "building")
	editor.undo()
	harness.check(castle.position == orig, "the eaten-release drag is undoable as one action")


# ---------------------------------------------------------------------------
# Right-click move, Lanes mode: lane points
# ---------------------------------------------------------------------------

func _test_move_lane_point(harness, editor) -> void:
	var lane = editor.map_root.get_node_or_null("lanes/mid")
	harness.check(lane is Line2D, "the scaffold's mid lane is available")
	if not (lane is Line2D):
		return
	var ui = ui_of(editor)
	var count_before := (lane as Line2D).get_point_count()
	var canvas: Transform2D = editor.get_viewport().get_canvas_transform()
	var orig: Vector2 = (lane as Line2D).get_point_position(0)
	var viewport_pos: Vector2 = LaneLogic.viewport_to_node_xform(lane as CanvasItem, canvas) * orig

	# Still in Buildings mode from the previous test: switching must unlight it.
	harness.check(editor.mode == "building", "the lane test starts in Buildings mode")
	ui.mode_requested.emit("lane")
	harness.check(editor.mode == "lane", "the mode switch enters Lanes mode")
	harness.check(not ui._mode_buttons["building"].button_pressed,
			"entering Lanes mode turns the Buildings button off")
	harness.check(editor.lane_overlay.lane == lane,
			"Lanes mode lights the overlay for the selected lane")

	# The left-click add handler is LEFT-only: the right button adds no point.
	editor._handle_lane_input(_rclick(viewport_pos, true))
	harness.check(editor._drag.is_empty(), "the lane add handler ignores the right button")
	harness.check((lane as Line2D).get_point_count() == count_before,
			"a right-press adds no lane point")

	editor._handle_drag_input(_rclick(viewport_pos, true), "lane")
	harness.check(editor._drag.get("kind") == "lane" and int(editor._drag.get("index", -2)) == 0,
			"a right-press on a lane point grabs that point")
	if editor._drag.get("kind") != "lane":
		editor._commit_pending()
		return
	harness.check(editor.lane_overlay.lane == lane,
			"the dragged lane shows in the overlay (the lanes node is hidden by design)")

	var pushed := viewport_pos + Vector2(192, -128)
	editor._handle_drag_input(_motion(pushed, MOUSE_BUTTON_MASK_RIGHT), "lane")
	var moved: Vector2 = (lane as Line2D).get_point_position(0)
	harness.check(moved != orig, "dragging moves the lane point")
	harness.check(int(moved.x) % 64 == 0 and int(moved.y) % 64 == 0,
			"a moved lane point snaps to the 64px grid (%s)" % moved)
	harness.check((lane as Line2D).get_point_count() == count_before,
			"dragging a point never inserts or deletes points")
	harness.check(editor.lane_overlay.lane == lane,
			"the overlay still shows the lane being dragged")

	editor._handle_drag_input(_rclick(viewport_pos, false), "lane")
	harness.check(editor._drag.is_empty(), "release commits the lane-point drag")
	harness.check(editor.lane_overlay.lane == lane,
			"Lanes mode keeps its overlay after the drag ends (the tool is still editing)")

	editor.undo()
	harness.check((lane as Line2D).get_point_position(0) == orig,
			"one undo restores the original lane point")
	editor.redo()
	harness.check((lane as Line2D).get_point_position(0) == moved,
			"redo re-applies the moved lane point")
	editor.undo()  # scaffold state as found
	harness.check((lane as Line2D).get_point_position(0) == orig,
			"the lane is restored for the next test")

	# Escape leaves lane mode, which is what clears the overlay.
	editor._unhandled_input(_key(KEY_ESCAPE))
	harness.check(editor.mode == "", "Escape exits Lanes mode")
	harness.check(editor.lane_overlay.lane == null, "leaving Lanes mode clears the overlay")


# A grab with no move leaves NO history entry, and each mode only grabs its own
# kind: lane points in Lanes mode, buildings in Buildings mode.
func _test_move_wiring(harness, editor) -> void:
	var ui = ui_of(editor)
	var history_before: int = editor.undo_redo.get_history_count()

	# Lanes mode must not grab a building, even landed exactly on it.
	var castle = editor.map_root.get_node("buildings/blue/castle")
	var castle_vp: Vector2 = LaneLogic.viewport_to_node_xform(castle.get_parent(),
			editor.get_viewport().get_canvas_transform()) * castle.get("position")
	ui.mode_requested.emit("lane")
	editor._handle_drag_input(_rclick(castle_vp, true), "lane")
	harness.check(editor._drag.is_empty(), "Lanes mode never grabs a building")
	editor._handle_drag_input(_rclick(castle_vp, false), "lane")

	# Buildings mode must not grab a lane point, even landed exactly on it.
	var lane = editor.map_root.get_node("lanes/mid")
	var lane_vp: Vector2 = LaneLogic.viewport_to_node_xform(lane as CanvasItem,
			editor.get_viewport().get_canvas_transform()) * (lane as Line2D).get_point_position(0)
	ui.mode_requested.emit("building")
	editor._handle_drag_input(_rclick(lane_vp, true), "building")
	harness.check(editor._drag.is_empty() or editor._drag.get("kind") == "building",
			"Buildings mode never grabs a lane point")
	# The scaffold puts its buildings ON the lane, so this press can now land on
	# a building's selection ring (see _buildings_pick) and grab THAT building -
	# which is what Buildings mode is for. What stays impossible is touching the
	# lane itself: kind scoping is the assertion, not "nothing at all".
	harness.check(not (editor._drag.get("node") is Line2D),
			"no lane node is grabbable in Buildings mode")
	editor._handle_drag_input(_rclick(lane_vp, false), "building")

	# The top-left viewport corner is far from every lane point and building of
	# the fit-framed scaffold (the panel itself is not in play: handlers are
	# invoked directly, not through routed input).
	editor._handle_drag_input(_rclick(Vector2.ZERO, true), "building")
	harness.check(editor._drag.is_empty(), "a right-press on empty ground grabs nothing")
	editor._handle_drag_input(_rclick(Vector2.ZERO, false), "building")

	# The windowed crash (pull request feedback): press a GRABBABLE building,
	# release without any motion. Nothing may error, no history entry may
	# appear, the drag state must clear, and the building stays put.
	var before: Vector2 = castle.get("position")
	editor._handle_drag_input(_rclick(castle_vp, true), "building")
	harness.check(not editor._drag.is_empty(), "the crash-path press grabbed the building")
	editor._handle_drag_input(_rclick(castle_vp, false), "building")
	harness.check(editor._drag.is_empty(), "a press-release with no motion ends the drag cleanly")
	harness.check(editor.undo_redo.get_history_count() == history_before,
			"a press-release with no motion commits no history entry")
	harness.check(castle.get("position") == before, "a no-motion grab leaves the building in place")
	harness.check(editor.undo_redo.get_history_count() == history_before,
			"the kind-scoped refusals committed no history entry either")

	# The drag was grabbable in Buildings mode only.
	editor._handle_drag_input(_rclick(castle_vp, true), "building")
	harness.check(not editor._drag.is_empty(), "Buildings mode grabs the scaffold castle")
	editor._handle_drag_input(_rclick(castle_vp, false), "building")

	# A mode switch commits an open drag exactly like release does.
	editor._handle_drag_input(_rclick(castle_vp, true), "building")
	ui.mode_requested.emit("")
	harness.check(editor._drag.is_empty(), "deselecting commits an open drag")
	harness.check(editor.mode == "", "the deselect reached no tool mode")

	# Escape exits the mode and unlights its button; History + log stay visible.
	ui.mode_requested.emit("tile")
	harness.check(_lit(ui) == ["tile"], "Tiles mode is lit after the switch")
	editor._unhandled_input(_key(KEY_ESCAPE))
	harness.check(editor.mode == "", "Escape exits the active mode")
	harness.check(_lit(ui).is_empty(), "Escape unlights the mode button")
	harness.check(_always_visible(ui), "Undo/Redo and the log are visible with no mode")


# ---------------------------------------------------------------------------
# The click path, not the signal path: the reported bug was that clicking
# Buildings (2) left the left panel with no tool box at all. Every other mode
# test here drives mode_requested.emit() or the 1-4 hotkeys, which cannot reach
# the failure - only a real Button press can, because the engine unpresses the
# previously lit button (firing ITS toggled(false)) before the clicked button
# reports its own toggled(true). Button.set_pressed() is that same path: it
# flips status.pressed, runs _unpress_group(), then _toggled() - the very
# sequence a mouse release produces.
# ---------------------------------------------------------------------------

func _test_mode_button_press(harness, editor) -> void:
	var ui = ui_of(editor)
	var events: Array = []
	var recorder := func(mode_name: String) -> void: events.append(mode_name)
	ui.mode_requested.connect(recorder)

	editor._set_mode("map")
	harness.check(_lit(ui) == ["map"], "Map mode is lit before the press test")
	harness.check(events.is_empty(), "a programmatic mode change emits no mode event")

	ui._mode_buttons["building"].set_pressed(true)
	harness.check(editor.mode == "building", "clicking Buildings (2) enters Buildings mode")
	harness.check(_lit(ui) == ["building"], "the Buildings button is the only lit button")
	harness.check(_visible_tools(ui) == ["building"],
			"clicking Buildings (2) shows the Buildings tool box (the reported empty left panel)")
	harness.check(events == ["building"],
			"one mode event: the outgoing mode's toggled(false) is a group switch, not a deselect")

	ui._mode_buttons["map"].set_pressed(true)
	harness.check(editor.mode == "map", "clicking Map mode (3) out of Buildings enters Map mode")
	harness.check(_lit(ui) == ["map"], "Map mode is the only lit button")
	harness.check(_visible_tools(ui) == ["map"], "the Map tool box replaces the Buildings one")
	harness.check(events == ["building", "map"], "the switch emitted exactly one new mode")

	# A genuine deselect: clicking the lit button again. The engine flips the
	# button's own status to false and reports toggled(false) with the group
	# empty - that one must still reach the editor as "".
	ui._mode_buttons["map"].set_pressed(false)
	harness.check(editor.mode == "", "clicking the lit mode button again deselects")
	harness.check(_lit(ui).is_empty(), "no button stays lit after a real deselect")
	harness.check(_visible_tools(ui).is_empty(),
			"with no mode selected the left panel keeps only History and the log")
	harness.check(events == ["building", "map", ""], "the real deselect still reports the empty mode")

	ui.mode_requested.disconnect(recorder)


# ---------------------------------------------------------------------------
# The other reported bug: right-clicking a building did nothing. A building is
# picked by its SELECTION FOOTPRINT - the circle the game itself click-selects
# with (collisions/select -> Collisions.setup -> selection_position/radius) -
# not by its origin. A tower's ring (r=45) sits 20px above the origin and its
# art reaches ~68px above it, so an origin-only pick could never reach the body
# a zoomed-in author is aiming at, and refused in silence.
# ---------------------------------------------------------------------------

func _test_building_footprint_pick(harness, editor) -> void:
	var map: Node = editor.map_root
	var ui = ui_of(editor)
	var tower = map.get_node_or_null("buildings/blue/tower")
	harness.check(tower != null, "the scaffold has a pre-placed tower to grab")
	if tower == null:
		return
	var select = tower.get_node_or_null("collisions/select")
	harness.check(select != null
			and tower.get("selection_radius") == select.shape.radius
			and tower.get("selection_position") == select.position,
			"installing a map fills selection data from collisions/select (the game's own click-select numbers)")

	var team: Node2D = tower.get_parent()
	var canvas: Transform2D = editor.get_viewport().get_canvas_transform()
	var xform: Transform2D = LaneLogic.viewport_to_node_xform(team, canvas)
	var ring_center: Vector2 = xform * (tower.position + tower.get("selection_position"))
	var origin_viewport: Vector2 = xform * tower.position
	# Straight above the ring, 6px outside it: further from the origin than the
	# 48px pick reach the origin-only pick measured, but ON the footprint the
	# author sees and the game click-selects with.
	var press: Vector2 = ring_center + Vector2(0.0, -(select.shape.radius * absf(xform.get_scale().x) + 6.0))
	harness.check(origin_viewport.distance_to(press) > 48.0,
			"the press is out of reach of the tower origin (%.1f px) - the old pick refused it"
			% origin_viewport.distance_to(press))

	ui.mode_requested.emit("building")
	editor._handle_drag_input(_rclick(press, true), "building")
	harness.check(not editor._drag.is_empty(), "right-clicking the tower's selection ring grabs it")
	if editor._drag.is_empty():
		return
	harness.check(editor._drag.get("node") == tower, "the ring grab picked the tower, not a neighbour")
	harness.check(float(editor._drag.get("distance", INF)) <= 48.0,
			"the ring grab lands inside the 48px pick reach (%.1f px)" % float(editor._drag.get("distance", 0.0)))

	# A footprint grab must not teleport the origin under the cursor on the first
	# motion: the grabbed point keeps its offset, and the snap still runs on the
	# origin, so a moved building lands where a freshly placed one would have.
	var before: Vector2 = tower.position
	var pushed: Vector2 = press + Vector2(64.0, 0.0)
	editor._handle_drag_input(_motion(pushed, MOUSE_BUTTON_MASK_RIGHT), "building")
	var after: Vector2 = tower.position
	harness.check(after != before, "dragging from the ring moves the tower")
	harness.check(int(after.x) % 64 == 0 and int(after.y) % 64 == 0,
			"a ring drag still lands on the 64px grid (%s)" % after)
	var expected: Vector2 = LaneLogic.snap_point(
			before + xform.affine_inverse().basis_xform(pushed - press))
	harness.check(after == expected,
			"a ring drag moves the tower by the drag delta, not by the grab offset (%s vs %s)"
			% [after, expected])

	editor._handle_drag_input(_rclick(pushed, false), "building")
	harness.check(editor._drag.is_empty(), "release commits the ring drag")
	editor.undo()
	harness.check(tower.position == before, "the ring drag is one undo action")

	# The silent half of the bug: a press that reaches nothing now says how far
	# off it was, in the same viewport pixels the pick compared.
	var log_before: String = ui._log.text
	var far := Vector2(4.0, 4.0)
	editor._handle_drag_input(_rclick(far, true), "building")
	harness.check(editor._drag.is_empty(), "a press far from every building still grabs nothing")
	harness.check(ui._log.text != log_before and ui._log.text.contains("px away"),
			"a near-miss press names the distance instead of refusing in silence")
	editor._handle_drag_input(_rclick(far, false), "building")

	editor._unhandled_input(_key(KEY_ESCAPE))
	harness.check(editor.mode == "", "Escape still exits Buildings mode")


# ---------------------------------------------------------------------------
# Team colors: New map shows red/red/blue/neutral, and an install RE-DERIVES
# them from each building's saved `team`. Sprite overrides inside a building
# instance cannot survive this editor's save path (pack() writes overrides only
# for nodes the packed root owns — pinned by test_map_editor.gd's roundtrip), so
# a map that comes back with the scenes' shipped animations has to be recolored
# on install, exactly like the game recolors on Unit.setup_team.
# ---------------------------------------------------------------------------

func _test_building_team_colors(harness, editor) -> void:
	var ui = ui_of(editor)
	ui.new_map_requested.emit()
	var map: Node = editor.map_root
	harness.check(map != null, "New map installs a scaffold to color-check")
	if map == null:
		return
	harness.check_equal(_body_color(map, "buildings/red/castle"), "red",
			"New map's red castle shows red")
	harness.check_equal(_body_color(map, "buildings/red/tower"), "red",
			"New map's red tower shows red")
	harness.check_equal(_body_color(map, "buildings/blue/barrack"), "default",
			"New map's blue barrack shows the shipped blue default")
	harness.check_equal(_body_color(map, "buildings/blue/camp"), "neutral",
			"New map's neutral camp shows neutral")

	# The reload case, simulated without touching disk (this file does no saves):
	# a scaffold whose building sprites are pushed back to the animation their
	# scenes ship, which is exactly what a save+reload leaves behind.
	var stale: Node = Scaffold.new().build_map()
	var reset := 0
	for team_dir in stale.get_node("buildings").get_children():
		for building in team_dir.get_children():
			var sprite := building.get_node_or_null("sprites/body") as AnimatedSprite2D
			if sprite != null:
				sprite.animation = "default"
				reset += 1
	harness.check_equal(reset, 10, "the stale fixture flattened all 10 scaffold buildings")

	editor._install_map(stale, "stale")
	harness.check_equal(_body_color(editor.map_root, "buildings/red/castle"), "red",
			"install re-derives red from the saved team")
	harness.check_equal(_body_color(editor.map_root, "buildings/red/tower"), "red",
			"install re-derives every red structure")
	harness.check_equal(_body_color(editor.map_root, "buildings/red/blacksmith"), "neutral",
			"install keeps a red-directory neutral neutral, not red")
	harness.check_equal(_body_color(editor.map_root, "buildings/blue/castle"), "default",
			"install leaves blue alone")


# ---------------------------------------------------------------------------
# Layer picker and reorder: the Tiles panel lists the map's OWN layers in the
# map's own draw order (Godot draws a container's children in tree order), Move
# layer up/down reorders a GROUND layer only, each move is one undo action, and
# the dropdown is rebuilt from the tree after every move/undo/redo so what the
# author sees is what the map will draw. A real mouse click cannot be simulated
# headless (tests/COVERAGE.md), so the buttons' enabled state and their `pressed`
# wiring are driven directly.
# ---------------------------------------------------------------------------

func _test_layer_reorder(harness, editor) -> void:
	var map: Node = editor.map_root
	var ui = ui_of(editor)
	if map == null or ui == null:
		harness.check(false, "the layer-reorder test needs a map and its UI")
		return
	var ground_container: Node = map.get_node("tiles/ground")
	var ground_count: int = Scaffold.GROUND_LAYERS.size()

	editor._set_mode("")
	ui.mode_requested.emit("tile")
	harness.check(editor.mode == "tile", "Tiles mode is active for the layer tests")

	# 1. The dropdown IS the map's layer list, in the map's draw order.
	harness.check_equal(ui._layer_option.item_count, ground_count + 2,
			"the layer picker lists one entry per ground texture, then Walls, then Trees")
	var listed: Array[String] = []
	for i in ui._layer_option.item_count:
		listed.append(ui._layer_option.get_item_text(i))
	harness.check_equal(listed, _map_layer_names(map), "the dropdown's items are the map's paintable layers in draw order")
	harness.check_equal(ui.selected_layer_path(), "tiles/ground/Ground",
			"the base ground layer is selected by default (it is the map's first layer)")
	harness.check_equal(ui.selected_layer_kind(), "ground", "and its kind is reported for the walls guard and the log")

	# 2. The Move buttons are greyed exactly where a move would do nothing — AND the
	#    reason reaches the log. That second half matters because a disabled Godot
	#    Button never emits `pressed` from a real click: greying alone would leave
	#    the author staring at a dimmed button with no explanation. The reason is
	#    reported when the selection lands, once per STATE, not once per click.
	harness.check(ui._move_up_button.disabled, "the first ground layer cannot move up: the button is greyed")
	harness.check(not ui._move_down_button.disabled, "but it can move down")
	var log_before_mud := String(ui._log.text)
	_select_layer(ui, "tiles/ground/Mud")
	harness.check(not ui._move_up_button.disabled and not ui._move_down_button.disabled,
			"a ground layer in the middle can move either way")
	harness.check_equal(String(ui._log.text), log_before_mud,
			"a layer that can move both ways is selected without a word about it")
	_select_layer(ui, "tiles/ground/Water")
	harness.check(not ui._move_up_button.disabled and ui._move_down_button.disabled,
			"the last ground layer can move up but not down")
	harness.check(_last_log_line(ui).contains("Move down disabled"),
			"and the greyed Move down says why, out loud, in the log")
	harness.check(_last_log_line(ui).contains("Move up works"),
			"naming the direction that still works, not only the one that does not")
	_select_layer(ui, "tiles/walls/Walls")
	harness.check(ui._move_up_button.disabled and ui._move_down_button.disabled,
			"Walls is a contract layer (gameplay reads it by name), so it never moves")
	harness.check(_last_log_line(ui).contains("contract layer"),
			"and the reason on screen is the contract, not an index in a list")
	_select_layer(ui, "tiles/trees/Trees")
	harness.check(ui._move_up_button.disabled and ui._move_down_button.disabled,
			"and neither does Trees")
	harness.check(_last_log_line(ui).contains("by name"),
			"the same reason, reported for the layer actually selected now")
	var log_before_repeat := String(ui._log.text)
	_select_layer(ui, "tiles/trees/Trees")
	harness.check_equal(String(ui._log.text), log_before_repeat,
			"selecting the same unmovable layer again does not repeat the note")
	_select_layer(ui, "tiles/ground/Ground")
	harness.check(_last_log_line(ui).contains("Move up disabled"),
			"Ground is the other end of the run, so landing on it explains the greyed Move up")

	# 3. The move itself, through the button's own `pressed` wiring.
	var before := _ground_child_names(ground_container)
	ui._move_down_button.pressed.emit()
	var after := _ground_child_names(ground_container)
	harness.check_equal(after[0], "Grass", "Move layer down drew Grass first")
	harness.check_equal(after[1], "Ground", "… and Ground took Grass's slot")
	harness.check_equal(ui.selected_layer_path(), "tiles/ground/Ground",
			"the moved layer stays selected: the pick list keeps the selection by PATH, not index")
	harness.check_equal(ui._layer_option.get_item_text(0), "Grass",
			"and the dropdown was rebuilt from the tree, so it shows the new order")
	harness.check(not ui._move_up_button.disabled and not ui._move_down_button.disabled,
			"Ground is now in the middle, so both directions are live again")

	# 4. One undo action per move, and the dropdown follows the undone tree — a
	# pick list that kept the old order would make the next stroke paint the
	# wrong layer.
	editor.undo()
	harness.check_equal(_ground_child_names(ground_container), before,
			"one undo restores the exact child order (move_child back to the captured index)")
	harness.check_equal(ui._layer_option.get_item_text(0), "Ground", "the dropdown followed the undo")
	editor.redo()
	harness.check_equal(_ground_child_names(ground_container), after, "redo re-applies the move")
	editor.undo()
	harness.check_equal(_ground_child_names(ground_container), before,
			"and the map is left in its original order for the tests that follow")

	# 5. The host refuses on its own, not just through greyed buttons: pressing
	# the Move up wiring while the first ground layer is selected must change
	# nothing and must say why. (A disabled Button still emits `pressed` when a
	# test emits it, which is what makes this guard testable headless.)
	_select_layer(ui, "tiles/ground/Ground")
	harness.check(ui._move_up_button.disabled, "the first ground layer has Move up greyed")
	var before_illegal := _ground_child_names(ground_container)
	ui._move_up_button.pressed.emit()
	harness.check_equal(_ground_child_names(ground_container), before_illegal,
			"and emitting it anyway moves nothing: the refusal is the host's, not just the UI's")
	harness.check(_has_log(ui, "REFUSED"), "a refused move says why in the log")

	# 6. An open stroke is its own undo step: a reorder commits it first, so
	# Ctrl+Z after a move never unwinds half a paint stroke.
	_select_layer(ui, "tiles/ground/Grass")
	var painted_layer: TileMapLayer = TileBrush.layer_for_path(map, "tiles/ground/Grass")
	var cells := TileBrush.paint_cells_for_local(painted_layer, Vector2(128, 128), _map_tile_px(map))
	editor._handle_tile_input(_click(_viewport_of(editor, painted_layer, cells[0]), true))
	harness.check(not editor._stroke.is_empty(), "a paint stroke is open")
	ui._move_up_button.pressed.emit()
	harness.check(editor._stroke.is_empty(), "the reorder commits the open stroke before it moves anything")
	harness.check_equal(_ground_child_names(ground_container)[0], "Grass",
			"Grass moved up one slot past Ground")
	harness.check_equal(_ground_child_names(ground_container)[1], "Ground", "and Ground took its old slot")
	editor.undo()  # undo the move, leaving the paint stroke in history below it
	harness.check_equal(_ground_child_names(ground_container), before_illegal, "that move undoes too")
	# Put the painted cells back so later tests start from a clean scaffold.
	for cell in cells:
		painted_layer.erase_cell(cell)
		painted_layer.erase_cell(TileBrush.mirrored_cell(cell, TileBrush.cell_size_of(painted_layer),
				TileBrush.mirror_size_for(painted_layer)))
	editor._set_mode("")


# ---------------------------------------------------------------------------
# One tile set per layer: the picker narrows to the set the layer is named
# after, the paint path guards on its own, and both say out loud what they do
# ---------------------------------------------------------------------------

func _test_layer_tile_sets(harness, editor) -> void:
	var map: Node = editor.map_root
	var ui = ui_of(editor)
	if map == null or ui == null:
		harness.check(false, "the tile-set tests need a map and its UI")
		return

	# 1. Entering Tiles mode names the tile set the selected layer paints with.
	#    The picker now offers one texture's tiles instead of the shared ground
	#    TileSet's 355, so this is the moment the author needs to be told.
	editor._set_mode("")
	ui.mode_requested.emit("tile")
	harness.check(editor.mode == "tile", "Tiles mode is active for the tile-set tests")
	harness.check(_last_log_line(ui).contains("paints only the tile set it is named after"),
			"entering Tiles mode says which tile set the selected layer paints with")

	# 2. Every ground layer's tile dropdown holds exactly ONE tile set — the one its
	#    name answers to — and the eight layers hold eight different ones. Asserted
	#    through names, because source ids are a TileSet ordering detail.
	var seen: Array[int] = []
	for layer_name in Scaffold.GROUND_LAYERS:
		var path := "%s/%s" % [TileBrush.GROUND_CONTAINER, layer_name]
		_select_layer(ui, path)
		var sources := _tile_set_sources(ui._picker_tiles)
		harness.check(not ui._tile_option.disabled, "'%s' offers a paintable tile picker" % layer_name)
		harness.check_equal(sources.size(), 1, "'%s' offers tiles from exactly one tile set" % layer_name)
		if sources.is_empty():
			continue
		harness.check(not seen.has(sources[0]),
				"and it is a tile set no other ground layer was offered")
		seen.append(sources[0])
		var layer := TileBrush.layer_for_path(map, path)
		var label := TileBrush.source_label(layer.tile_set, sources[0])
		harness.check(TileBrush.names_match(layer_name, label),
				"'%s' answers to the tile set '%s'" % [layer_name, label])
	harness.check_equal(seen.size(), Scaffold.GROUND_LAYERS.size(),
			"eight ground layers answer to eight different tile sets")

	# 3. The exception is the contract layer, and it is a gameplay one: the walls
	#    TileSet's sources ARE teams, so 'Walls' keeps every source in its TileSet.
	_select_layer(ui, "tiles/walls/Walls")
	var wall_sources := _tile_set_sources(ui._picker_tiles)
	var walls: TileMapLayer = TileBrush.layer_for_path(map, TileBrush.CONTRACT_LAYERS["walls"])
	harness.check(wall_sources.size() == walls.tile_set.get_source_count() and wall_sources.size() >= 2,
			"the walls layer keeps BOTH team sources — its whole TileSet")

	# 4. Painting with the layer's own tile set works, through the real click path.
	_select_layer(ui, "tiles/ground/Mud")
	var mud: TileMapLayer = TileBrush.layer_for_path(map, "tiles/ground/Mud")
	var mud_cells_before := mud.get_used_cells().size()
	var mud_target: Vector2 = _viewport_of(editor, mud, Vector2i(24, 32))
	editor._handle_tile_input(_click(mud_target, true))
	editor._commit_pending()
	harness.check(mud.get_used_cells().size() > mud_cells_before,
			"a layer paints with the tile set it is named after")

	# 5. The guard is the host's, not the picker's. The way a foreign tile really
	#    reaches the paint path is a pick list that was never rebuilt: selecting a
	#    layer through OptionButton.select() does NOT emit item_selected (probed on
	#    4.7.2 — the very reason _select_layer refreshes by hand), so a selection
	#    without a rebuild leaves the PREVIOUS layer's tiles in the list.
	_select_layer(ui, "tiles/walls/Walls")
	var stale_tiles := _tile_set_sources(ui._picker_tiles)
	for i in ui._layer_option.item_count:
		if ui._layer_option.get_item_metadata(i) == "tiles/ground/Mud":
			ui._layer_option.select(i)  # deliberately NO refresh_tile_picker()
			break
	harness.check_equal(ui.selected_layer_path(), "tiles/ground/Mud", "the layer selection moved")
	harness.check_equal(_tile_set_sources(ui._picker_tiles), stale_tiles,
			"…and the tile list is still the walls layer's — a stale pick list, as designed")
	var log_before := String(ui._log.text)
	var foreign_cells_before := mud.get_used_cells().size()
	editor._handle_tile_input(_click(mud_target, true))
	editor._commit_pending()
	harness.check_equal(mud.get_used_cells().size(), foreign_cells_before,
			"a tile from another tile set is refused: nothing is painted")
	harness.check(editor._stroke.is_empty(), "and the refused paint never opened a stroke or an undo action")
	harness.check(_last_log_line(ui).contains("REFUSED:"), "the refusal reaches the log")
	harness.check(_last_log_line(ui).contains("paints only the tile set it is named after"),
			"stating the rule rather than just refusing")
	harness.check(_last_log_line(ui).contains("'Mud'"), "naming the layer the author has selected")
	# The refused tile is reported by ID, not by name. Source ids collide between
	# TileSets — the tile in the picker here is source 0 of the WALLS TileSet, whose
	# name is 'Wall Blue', while source 0 of the ground TileSet this layer shares is
	# 'Ground' — so a note that labelled it from the target layer's TileSet would
	# tell the author a tile set the tile never came from.
	harness.check(_last_log_line(ui).contains("of the tile set it last listed"),
			"and it says where the tile came from as honestly as it can: the picker's listing, by id")
	harness.check(not _last_log_line(ui).contains("'Wall Blue'"),
			"…never naming a tile set it has no way to identify")
	ui.refresh_tile_picker()  # the picker catches back up with the selection

	# 6. A ground layer named after NOTHING in the TileSet: the dropdown reads
	#    "no tiles", and says why — once per state, not once per refresh.
	var hand := TileMapLayer.new()
	hand.name = "Sand"
	hand.tile_set = mud.tile_set
	map.get_node(TileBrush.GROUND_CONTAINER).add_child(hand)
	ui.refresh_tile_picker()
	_select_layer(ui, "tiles/ground/Sand")
	harness.check_equal(ui._tile_option.item_count, 1, "an empty palette keeps one placeholder item")
	harness.check_equal(ui._tile_option.get_item_text(0), "no tiles", "…which honestly reads 'no tiles'")
	harness.check_equal(ui._tile_option.text, "no tiles",
			"…and says it on its own face too, not only inside the popup")
	harness.check(_last_log_line_with(ui, "no tile set it is named after").contains("no tiles to paint with"),
			"and the log says why the picker is empty")
	harness.check(_last_log_line_with(ui, "no tile set it is named after").contains("'mud'"),
			"naming tile sets the layer could be renamed to")
	var log_before_repeat := String(ui._log.text)
	_select_layer(ui, "tiles/ground/Sand")
	harness.check_equal(String(ui._log.text), log_before_repeat,
			"the same state is reported once, not once per click")
	var hand_cells_before := hand.get_used_cells().size()
	editor._handle_tile_input(_click(_viewport_of(editor, hand, Vector2i(24, 32)), true))
	editor._commit_pending()
	harness.check_equal(hand.get_used_cells().size(), hand_cells_before,
			"and a layer with no tile set cannot be painted into")
	# ...because the paint path STOPPED, and said so. An empty pick list hands over a
	# tile with no source_id, and a paint handed source -1 is not a no-op: set_cell
	# ERASES (pinned in test_tile_brush_logic.gd). Without this bail a left-click on
	# 'Sand' would have deleted the ground under it and called it "Paint tiles".
	harness.check(_last_log_line(ui).contains("No tile selected — the picker has nothing for the"),
			"the paint path says it stopped because the picker offered nothing")
	harness.check(_last_log_line(ui).contains("tiles/ground/Sand"),
			"…naming the layer it refused to paint on")
	# Leave the map exactly as the tests that follow expect it: no extra layer,
	# no open mode. `hand` is a CHILD of the editor's own map, so it is detached
	# and freed here rather than being freed under its parent.
	map.get_node(TileBrush.GROUND_CONTAINER).remove_child(hand)
	hand.free()
	ui.refresh_tile_picker()
	var expected_ground: Array[String] = []
	for layer_name in Scaffold.GROUND_LAYERS:
		expected_ground.append(layer_name)
	harness.check_equal(_ground_child_names(map.get_node(TileBrush.GROUND_CONTAINER)), expected_ground,
			"the hand-added layer is gone, so later tests see the scaffold's own ground layers")
	editor._set_mode("")


# ---------------------------------------------------------------------------
# The tile picker shows previews three textures wide, not one per row
# ---------------------------------------------------------------------------
# A ground texture's tile set is 47-55 tiles (the shipping autotiling blobs), and
# an OptionButton's popup is a PopupMenu, which lays items out one per row with no
# column layout of any kind: at the 96px preview box the author could reach a
# handful of a 47-row stack before it ran off the bottom of the window. The picker
# is now addons/map_editor/tile_picker.gd — its own PopupPanel holding a
# GridContainer three cells wide — so the whole texture stands 16 rows tall
# instead of 47, the popup is capped to what the window has, and the rest of the
# atlas scrolls INSIDE the popup rather than off the screen.

func _test_tile_picker_grid(harness, editor) -> void:
	var ui = ui_of(editor)
	if ui == null:
		harness.check(false, "the tile picker tests need the editor's UI")
		return
	ui.new_map_requested.emit()
	ui.mode_requested.emit("tile")
	var picker = ui._tile_option
	harness.check(not (picker is OptionButton),
			"the tile picker is no longer a one-per-row dropdown")
	var grid: GridContainer = picker.get_node_or_null("TilePickerPopup/TilePickerScroll/TilePickerGrid")
	var scroller: ScrollContainer = picker.get_node_or_null("TilePickerPopup/TilePickerScroll")
	var popup: PopupPanel = picker.get_node_or_null("TilePickerPopup")
	harness.check(grid != null and scroller != null and popup != null,
			"it opens its own PopupPanel holding a GridContainer (4.7.2 PopupMenus have no columns)")
	if grid == null or scroller == null or popup == null:
		editor._set_mode("")
		return

	_select_layer(ui, "tiles/ground/Grass")
	var items: int = picker.item_count
	harness.check(items == ui._picker_tiles.size() and items >= 40,
			"'Grass' offers all %d of its tile set's tiles, which is the density problem" % items)
	harness.check_equal(grid.columns, TilePicker.PICKER_COLUMNS, "the grid is PICKER_COLUMNS wide")
	harness.check_equal(grid.columns, 3, "…and that number is three textures per row")
	harness.check_equal(grid.get_child_count(), items, "one grid cell per offered tile")
	var previews_ok := true
	for i in grid.get_child_count():
		if (grid.get_child(i) as Button).icon == null:
			previews_ok = false
	harness.check(previews_ok, "every cell carries its own preview, so a row reads as textures")

	# The layout as the author sees it: three previews across, one row per THREE
	# tiles. Asserted off the controls' own minimum sizes, which Godot computes
	# without needing a laid-out frame.
	var cell_px := float(TilePicker.PICKER_ICON_PX)
	var gap := float(TilePicker.CELL_GAP)
	var rows := int(ceil(items / float(TilePicker.PICKER_COLUMNS)))
	var grid_min: Vector2 = grid.get_combined_minimum_size()
	harness.check_equal(grid_min.x, cell_px * TilePicker.PICKER_COLUMNS + gap * (TilePicker.PICKER_COLUMNS - 1),
			"one row is exactly three previews wide")
	harness.check_equal(grid_min.y, cell_px * rows + gap * (rows - 1),
			"and %d tiles stand %d rows tall" % [items, rows])
	harness.check(grid_min.y < cell_px * items,
			"…a third of the height the one-wide list needed (%d rows, not %d)" % [rows, items])

	# The popup asks for what the window has and scrolls the rest inside itself.
	picker._open_popup()
	harness.check(scroller.custom_minimum_size.y > 0.0 \
			and scroller.custom_minimum_size.y <= TilePicker.POPUP_MAX_HEIGHT,
			"the popup is capped at POPUP_MAX_HEIGHT instead of asking for every row")
	harness.check(scroller.custom_minimum_size.y < grid_min.y,
			"…so a full atlas does not fit in it, which is what makes it scroll")
	harness.check(grid.size.y > scroller.size.y,
			"and the grid really is taller than the box it is shown in (%.0f in %.0f)" % [grid.size.y, scroller.size.y])

	# A cell click goes through the engine's own toggle path (BaseButton has no
	# press() to call headless) and lands on the host as the tile to paint.
	var picked: Array[int] = []
	picker.item_selected.connect(func(index: int) -> void: picked.append(index))
	var cell: Button = grid.get_child(7)
	cell.set_pressed(true)
	harness.check_equal(picked.size(), 1, "a grid click reports one picked tile")
	harness.check_equal(picked[0], 7, "…the cell that was clicked")
	harness.check_equal(picker.selected, 7, "…and the picker holds it")
	harness.check_equal(ui.selected_tile(), ui._picker_tiles[7],
			"…and the host's paint path reads THAT tile out of its own pick list")
	harness.check(not popup.visible, "…and the popup closes on the pick, back to the map")
	cell.set_pressed(false)  # clicking the cell that is already lit would unlight it
	harness.check(cell.button_pressed,
			"clicking the picked tile again re-lights it: the picker is never left holding nothing")
	harness.check_equal(picker.selected, 7, "…with the selection untouched")
	var reported := picked.size()
	picker.select(3)
	harness.check_equal(picked.size(), reported,
			"select() is a state change, not a click — no item_selected, the same 4.7.2 quirk the layer dropdown has")
	harness.check_equal(_lit_cells(grid), [3], "…and the lit cell follows the selection")
	harness.check_equal(picker.text, picker.get_item_text(3),
			"the picker's face keeps reading the picked tile's label, as the dropdown's did")

	# Parity is structural now: one control, both editors. The dock is editor-only
	# and never instantiated headless, so its half is pinned through its source.
	harness.check_equal(String(picker.get_script().resource_path),
			"res://addons/map_editor/tile_picker.gd",
			"the runtime picker IS the shared control, not a runtime-only copy of it")
	var dock_source := FileAccess.get_file_as_string("res://addons/map_editor/editor_dock.gd")
	harness.check(dock_source.contains("res://addons/map_editor/tile_picker.gd"),
			"and the Godot-editor dock preloads the same control, so the two pickers cannot drift apart")
	editor._set_mode("")


# Which grid cells are lit, as indexes. A picker with the wrong cell lit looks
# right until a click paints a tile the author never looked at.
func _lit_cells(grid: GridContainer) -> Array[int]:
	var lit: Array[int] = []
	for i in grid.get_child_count():
		if (grid.get_child(i) as Button).button_pressed:
			lit.append(i)
	return lit


# Pick a layer in the dropdown by its PATH (the pick list is the map's order, so
# an index is not a stable address once layers are reordered) and then run the
# same rebuild a real click triggers: OptionButton.select() does NOT emit
# item_selected (probed on 4.7.2), so without this the picker-side state — the
# Move buttons — would stay as the previous selection left it.
func _select_layer(ui, path: String) -> void:
	for i in ui._layer_option.item_count:
		if ui._layer_option.get_item_metadata(i) == path:
			ui._layer_option.select(i)
			ui.refresh_tile_picker()
			return



func _map_layer_names(map: Node) -> Array[String]:
	var names: Array[String] = []
	for entry in TileBrush.paintable_layers(map):
		names.append(String(entry["name"]))
	return names


func _ground_child_names(container: Node) -> Array[String]:
	var names: Array[String] = []
	for child in container.get_children():
		if child is TileMapLayer:
			names.append(child.name)
	return names


func _has_log(ui, needle: String) -> bool:
	return needle in String(ui._log.text)


# Which TILE SETS a pick list offers, as the distinct source ids it carries, in
# first-seen order. A ground layer's list must hold exactly one; the walls
# layer's must hold its TileSet's whole set (its sources ARE the two teams).
func _tile_set_sources(tiles: Array[Dictionary]) -> Array[int]:
	var sources: Array[int] = []
	for tile in tiles:
		var source_id: int = int(tile["source_id"])
		if not sources.has(source_id):
			sources.append(source_id)
	return sources


# The newest line the editor logged. `log_line()` ends every line with "\n", so the
# last element of a split is empty and the newest line is the one before it. Used
# where the test must know WHICH thing the editor said last, not merely that it
# said it at some point.
func _last_log_line(ui) -> String:
	var lines: Array = String(ui._log.text).split("\n")
	for i in range(lines.size() - 1, -1, -1):
		if String(lines[i]).strip_edges() != "":
			return String(lines[i])
	return ""


# The NEWEST log line that talks about a subject, found by searching backwards for
# a needle. A note is not always the very last line — selecting a layer reports the
# empty-palette note and then the Move buttons' note — so an assertion about the
# WORDING of one note needs that note's line, not whatever was said last.
func _last_log_line_with(ui, needle: String) -> String:
	var lines: Array = String(ui._log.text).split("\n")
	for i in range(lines.size() - 1, -1, -1):
		if String(lines[i]).contains(needle):
			return String(lines[i])
	return ""


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func ui_of(editor) -> Node:
	return editor.get_node("UILayer/EditorUI")


# The animation a building's main sprite shows — in this project the team color
# is an animation swap on sprites/body (Unit.set_anim), so reading it is how a
# headless test sees a COLOR.
func _body_color(map: Node, building_path: String) -> String:
	var sprite := map.get_node_or_null(building_path + "/sprites/body") as AnimatedSprite2D
	if sprite == null:
		return "<missing sprite>"
	return sprite.animation


# Which mode buttons are lit / which per-mode tool boxes are visible, as ordered
# lists so one assertion covers "exactly one, and the right one".
func _lit(ui) -> Array:
	var lit: Array = []
	for mode_name in ui._mode_buttons:
		if ui._mode_buttons[mode_name].button_pressed:
			lit.append(mode_name)
	return lit


func _visible_tools(ui) -> Array:
	var shown: Array = []
	for mode_name in ui._mode_tools:
		if ui._mode_tools[mode_name].visible:
			shown.append(mode_name)
	return shown


func _always_visible(ui) -> bool:
	var history = ui.get_node_or_null("ToolPanel/Tools/HistoryRow")
	if history == null or not history.visible:
		return false
	var undo_button = ui.get_node_or_null("ToolPanel/Tools/HistoryRow/Undo")
	var redo_button = ui.get_node_or_null("ToolPanel/Tools/HistoryRow/Redo")
	if undo_button == null or redo_button == null:
		return false
	if not undo_button.visible or not redo_button.visible:
		return false
	return ui._log != null and ui._log.visible


func _log_contract_ok(ui) -> bool:
	var log = ui._log
	if log == null:
		return false
	if log.fit_content:
		return false
	if not log.scroll_following:
		return false
	if log.mouse_filter != Control.MOUSE_FILTER_STOP:
		return false
	if not (log.size_flags_vertical & Control.SIZE_EXPAND_FILL):
		return false
	return log.get_parent() == ui.get_node_or_null("ToolPanel/Tools")


func _panels_stop_mouse(ui) -> bool:
	if ui.mouse_filter != Control.MOUSE_FILTER_IGNORE:
		return false
	var tool_panel = ui.get_node_or_null("ToolPanel")
	var mode_panel = ui.get_node_or_null("ModePanel")
	if tool_panel == null or mode_panel == null:
		return false
	return tool_panel.mouse_filter == Control.MOUSE_FILTER_STOP \
			and mode_panel.mouse_filter == Control.MOUSE_FILTER_STOP


# The corner check is anchor-based (the layout preset itself is not a readable
# property): TOP_RIGHT anchors the panel's left AND right edges to the right
# side and its top to 0, and it grows leftwards so four buttons never spill off
# the screen.
func _anchored_top_right(ui) -> bool:
	var mode_panel = ui.get_node_or_null("ModePanel")
	if mode_panel == null:
		return false
	if mode_panel.anchor_left != 1.0 or mode_panel.anchor_right != 1.0:
		return false
	if mode_panel.anchor_top != 0.0 or mode_panel.anchor_bottom != 0.0:
		return false
	return mode_panel.grow_horizontal == Control.GROW_DIRECTION_BEGIN


func _collect_scroll_containers(node: Node, found: Array[Node]) -> void:
	for child in node.get_children():
		if child is ScrollContainer:
			found.append(child)
		# A popup is its own Window, not part of a panel: the pinned contract is
		# that nothing the author relies on in the panels scrolls out of reach. The
		# tile picker's popup (tile_picker.gd, D21) is a transient window the author
		# opens on purpose and closes on a pick, and it scrolls its own atlas
		# overflow — so its subtree is not the thing this check is guarding.
		if child is Window:
			continue
		_collect_scroll_containers(child, found)


func _map_tile_px(map: Node) -> int:
	var raw = map.get("tile_size")
	if (raw is int or raw is float) and raw > 0:
		return int(raw)
	return 64


# The viewport point at the CENTRE of one layer cell (the layer's node->viewport
# transform applied to the middle of the cell), so a synthetic click never
# depends on where the camera happened to center the view.
func _viewport_of(editor, layer: TileMapLayer, cell: Vector2i) -> Vector2:
	var canvas: Transform2D = editor.get_viewport().get_canvas_transform()
	var step := Vector2(TileBrush.cell_size_of(layer))
	return LaneLogic.viewport_to_node_xform(layer, canvas) * (Vector2(cell) * step + step * 0.5)



func _all_cells_empty(layer: TileMapLayer, cells: Array[Vector2i]) -> bool:
	for cell in cells:
		var twin := TileBrush.mirrored_cell(cell, TileBrush.cell_size_of(layer),
				TileBrush.mirror_size_for(layer))
		if layer.get_cell_source_id(cell) != -1:
			return false
		if twin != cell and layer.get_cell_source_id(twin) != -1:
			return false
	return true


func _click(pos: Vector2, pressed: bool) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = pressed
	e.position = pos
	return e


# The M6 grab/release event: MOUSE_BUTTON_RIGHT, used for both press and release.
func _rclick(pos: Vector2, pressed: bool) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_RIGHT
	e.pressed = pressed
	e.position = pos
	return e


func _motion(pos: Vector2, mask: int) -> InputEventMouseMotion:
	var e := InputEventMouseMotion.new()
	e.position = pos
	e.button_mask = mask
	return e


func _key(keycode: Key, ctrl: bool = false) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = keycode
	e.pressed = true
	e.ctrl_pressed = ctrl
	return e
