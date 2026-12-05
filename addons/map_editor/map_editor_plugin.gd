@tool
extends EditorPlugin

# Map editor plugin: registers the dock that scaffolds new map scenes and
# validates them against the runtime contract, plus the lane-drawing canvas
# mode. All decision logic lives in lane_logic.gd / map_scaffold.gd /
# map_validator.gd (headless-testable); this file only moves editor input.

const DockScript := preload("res://addons/map_editor/editor_dock.gd")
const LaneLogic := preload("res://addons/map_editor/lane_logic.gd")
const BuildingLogic := preload("res://addons/map_editor/building_logic.gd")
const TileBrush := preload("res://addons/map_editor/tile_brush_logic.gd")

var _dock: Control
var _lane_mode := false
var _placement_mode := false
var _tile_mode := false
# The scene root the dock's tile pick list currently describes. _sync_dock_to_scene
# compares against it so a pick-list rebuild happens once per scene, not once per
# node selection inside that scene.
var _picker_scene: Node = null
# Active paint stroke: {"layer": TileMapLayer, "erase": bool,
# "undo": {"x:y": old cell state}} — one undo_redo action per stroke.
var _stroke: Dictionary = {}


func _enter_tree() -> void:
	_dock = DockScript.new()
	_dock.name = "Map Editor"
	_dock.lane_mode_requested.connect(_set_lane_mode)
	_dock.new_lane_requested.connect(_add_lane)
	_dock.building_mode_requested.connect(_set_building_mode)
	_dock.tile_mode_requested.connect(_set_tile_mode)
	# The dock's Move up / Move down buttons report a delta; the node move and its
	# single undo action happen here, where EditorUndoRedoManager lives.
	_dock.layer_move_requested.connect(_on_layer_move)
	add_control_to_dock(DOCK_SLOT_LEFT_UR, _dock)
	# The dock's layer dropdown is a picture of the tree of the scene being edited,
	# and its order watch (editor_dock.gd::_watch_ground_order) is bound to that
	# scene's tiles/ground container, so opening, switching or closing a scene has
	# to re-read it. Probed 4.7.2 signatures: scene_changed(scene_root: Node) and
	# scene_closed(filepath: String) — one argument each, different types, hence two
	# handlers. The third hook is _edit (see below). All three funnel into
	# _sync_dock_to_scene, which refreshes at most once per scene ROOT so selecting
	# a lane or a building inside the same map does not rebuild the tile icons.
	scene_changed.connect(_on_scene_changed)
	scene_closed.connect(_on_scene_closed)


# Canvas input forwarding is gated on the plugin HANDLING the currently
# edited object (see EditorPlugin._handles docs): without _handles the editor
# never calls _forward_canvas_gui_input/_forward_canvas_draw_over_viewport
# and lane-drawing clicks are silently dropped. We handle any node that
# belongs to a BaseMap scene, so the mode survives selecting lanes/buildings
# while editing a map — and never fires in unrelated scenes.
func _handles(object: Object) -> bool:
	if not (object is Node):
		return false
	var node := object as Node
	if not node.is_inside_tree() or node.get_tree() == null:
		return false
	return node.get_tree().edited_scene_root is BaseMap


# Required companions of _handles; the lane tool keeps no per-object state.
# _edit IS the reliable "what am I editing now" callback — it is what catches a
# switch between two already-open scene tabs, which scene_changed (documented for a
# scene that has just been opened) does not promise to report.
func _edit(_object: Object) -> void:
	_sync_dock_to_scene()


func _make_visible(_visible: bool) -> void:
	pass


# Re-read the dock's layer / tile / block pick list when the editor has moved to a
# different scene, which also rebinds the dock's tiles/ground order watch to the new
# scene's container (that rebind lives in refresh_tile_picker). Gated on the tile
# tools being on screen — entering tile mode refreshes anyway — and on the ROOT
# actually changing, because a rebuild regenerates the tile preview icons.
func _sync_dock_to_scene() -> void:
	if not _tile_mode or _dock == null:
		return
	if _picker_scene != null and not is_instance_valid(_picker_scene):
		# GDScript compares a freed reference as unequal, which would otherwise make
		# every _edit refresh. A closed scene's watch dies with its container.
		_picker_scene = null
	var root: Node = EditorInterface.get_edited_scene_root()
	if root == _picker_scene:
		return
	_picker_scene = root
	# The notes the dock deduplicates by TEXT describe the scene that was here
	# before; drop them so the next scene's identically named layer is explained
	# rather than silently swallowed.
	_dock.forget_refusal_notes()
	_dock.refresh_tile_picker()


func _on_scene_changed(_scene_root: Node) -> void:
	_sync_dock_to_scene()


# scene_closed fires while the closing scene is STILL in the tree (its nodes are
# freed just after the signal), so reading the tree right now would re-list the
# dying scene's layers and rebind the watch to a container about to be freed. One
# deferred step lands on whatever scene the editor ends up on — possibly none, which
# is the honest thing for the dropdown to say.
func _on_scene_closed(_filepath: String) -> void:
	_picker_scene = null
	if _tile_mode and _dock != null:
		_sync_dock_to_scene.call_deferred()


func _exit_tree() -> void:
	if _dock != null:
		remove_control_from_docks(_dock)
		_dock.free()
		_dock = null


# ---------------------------------------------------------------------------
# Lane drawing mode (Phase 2): left-click adds snapped points to the target
# lane, Escape (or the dock toggle) leaves the mode.
# ---------------------------------------------------------------------------

func _set_lane_mode(active: bool) -> void:
	if _lane_mode == active:
		return
	_lane_mode = active
	if active and _placement_mode:
		_placement_mode = false  # modes are mutually exclusive
		_dock.set_building_mode_active(false)
	if active and _tile_mode:
		_tile_mode = false
		_commit_stroke()
		_dock.set_tile_mode_active(false)
	if _dock != null:
		_dock.set_lane_mode_active(active)  # keep the toggle in sync on Escape
	if active:
		# Make the editor treat the map root as the edited object right now, so
		# _handles/_forward_canvas_gui_input kick in even if the user has
		# nothing selected (or a non-map scene object was last edited).
		var map_root := _map_root()
		if map_root != null:
			EditorInterface.edit_node(map_root)
		var lane := LaneLogic.target_lane(map_root, _selected_nodes())
		if lane != null:
			_dock.log_line("Draw-lanes ON: left-click adds snapped points to '%s'; Escape exits." % lane.name)
		else:
			_dock.log_line("Draw-lanes ON, but there is no lane to edit — use 'New lane' first.")
	else:
		_dock.log_line("Draw-lanes OFF.")
	update_overlays()  # redraw the overlay when entering/leaving the mode


# ---------------------------------------------------------------------------
# Building placement mode (Phase 3): pick a scene + team in the dock, then
# left-click instances it under buildings/<team> at the clicked world spot.
# ---------------------------------------------------------------------------

func _set_building_mode(active: bool) -> void:
	if _placement_mode == active:
		return
	_placement_mode = active
	if active and _lane_mode:
		_lane_mode = false  # modes are mutually exclusive
		_dock.set_lane_mode_active(false)
	if active and _tile_mode:
		_tile_mode = false
		_commit_stroke()
		_dock.set_tile_mode_active(false)
	if _dock != null:
		_dock.set_building_mode_active(active)  # keep the toggle in sync on Escape
	if active:
		# Same _handles bootstrap as lane mode: make the editor treat the map
		# root as the edited object so canvas input starts flowing.
		var map_root := _map_root()
		if map_root != null:
			EditorInterface.edit_node(map_root)
		var scene: String = _dock.selected_building_scene()
		if scene == "":
			_dock.log_line("Place-buildings ON, but the palette is empty — is unit/buildings/ still populated?")
		else:
			_dock.log_line("Place-buildings ON: left-click places '%s' (team '%s'); Escape exits."
					% [BuildingLogic.building_base_name(scene), _dock.selected_team()])
	else:
		_dock.log_line("Place-buildings OFF.")
	update_overlays()


func _add_lane() -> void:
	var map_root := _map_root()
	if map_root == null:
		return
	var lanes_node = map_root.get_node_or_null("lanes")
	if lanes_node == null:
		push_warning("Map Editor: the open scene has no 'lanes' node.")
		return

	var lane := Line2D.new()
	lane.name = LaneLogic.next_lane_name(lanes_node)
	lane.default_color = Color(1, 1, 1, 0.196078)

	var undo_redo := get_undo_redo()
	undo_redo.create_action("Add lane")
	undo_redo.add_do_method(lanes_node, "add_child", lane)
	undo_redo.add_do_method(lane, "set_owner", map_root)
	undo_redo.add_do_reference(lane)
	undo_redo.add_undo_method(lanes_node, "remove_child", lane)
	undo_redo.add_undo_method(lane, "queue_free")
	undo_redo.commit_action()


func _forward_canvas_gui_input(event: InputEvent) -> bool:
	if not (_lane_mode or _placement_mode or _tile_mode):
		return false

	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		if _lane_mode:
			_set_lane_mode(false)
		if _placement_mode:
			_set_building_mode(false)
		if _tile_mode:
			_set_tile_mode(false)
		return true

	if event is InputEventMouseButton:
		if _lane_mode and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			_add_lane_point(event.position)
			return true
		if _placement_mode and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			_place_building(event.position)
			return true
		if _tile_mode:
			# Left button paints, right button erases; both drag.
			if event.button_index == MOUSE_BUTTON_LEFT:
				if event.pressed:
					_paint_at(event.position, false)
				else:
					_commit_stroke()
				return true
			if event.button_index == MOUSE_BUTTON_RIGHT:
				if event.pressed:
					_paint_at(event.position, true)
				else:
					_commit_stroke()
				return true
		return false

	if event is InputEventMouseMotion and _tile_mode and not _stroke.is_empty():
		_paint_at(event.position, _stroke.erase)
		return true

	return false


func _add_lane_point(viewport_pos: Vector2) -> void:
	var map_root := _map_root()
	if map_root == null:
		return
	var lane := LaneLogic.target_lane(map_root, _selected_nodes())
	if lane == null:
		push_warning("Map Editor: no lane to draw on — select a lane or use 'New lane'.")
		return

	# Clicks arrive in the 2D editor's VIEWPORT space. In Godot 4.7 the editor
	# camera (pan/zoom) is the scene SubViewport's global_canvas_transform
	# (CanvasItemEditor pushes its transform there via
	# EditorNode::get_scene_root()->set_global_canvas_transform()); the plain
	# canvas_transform stays identity, which is why the earlier
	# get_global_transform_with_canvas() attempt was near-identity too.
	# viewport_to_node_xform() composes that camera with the lane's global
	# transform, so its inverse yields lane-local coordinates directly
	# (Line2D points are local) and always tracks pan/zoom.
	var xform := LaneLogic.viewport_to_node_xform(
			lane, lane.get_viewport().get_global_canvas_transform())
	var local := LaneLogic.snap_point(xform.affine_inverse() * viewport_pos)
	var index := LaneLogic.insertion_index(lane, local)

	var undo_redo := get_undo_redo()
	undo_redo.create_action("Add lane point")
	undo_redo.add_do_method(lane, "add_point", local, index)
	undo_redo.add_undo_method(lane, "remove_point", index)
	undo_redo.commit_action()
	if _dock != null:
		_dock.log_line("Added point %d at %s to '%s' (clicked %s; lane xform origin %s)" % [
			index, local, lane.name, viewport_pos, xform.origin,
		])
	update_overlays()


func _place_building(viewport_pos: Vector2) -> void:
	var map_root := _map_root()
	if map_root == null:
		return
	var scene_path: String = _dock.selected_building_scene()
	if scene_path == "":
		push_warning("Map Editor: building palette is empty — nothing to place.")
		return
	# The chosen team is the METADATA (blue/red/neutral); the parent
	# directory follows it, with neutrals hosted under an existing team dir
	# (the validator only allows blue/red children under 'buildings').
	var team: String = _dock.selected_team()
	var parent_team := team
	if team == "neutral":
		parent_team = BuildingLogic.neutral_host_team(map_root)
		if parent_team == "":
			push_warning("Map Editor: no buildings/blue or buildings/red to host a neutral building.")
			return
	var base_name := BuildingLogic.building_base_name(scene_path)
	if not BuildingLogic.is_placement_allowed(base_name, team):
		_dock.log_line("REFUSED: a %s cannot be neutral — the win condition needs buildings/<team>/%s. Pick blue or red." % [base_name, base_name])
		return
	var team_node := BuildingLogic.place_target(map_root, parent_team)
	if team_node == null:
		push_warning("Map Editor: the open scene has no 'buildings/%s' node." % parent_team)
		return
	var lane := LaneLogic.target_lane(map_root, _selected_nodes())
	if lane == null:
		push_warning("Map Editor: no lane to derive subtype from — draw a lane first.")
		return

	# Clicks arrive in the 2D editor's VIEWPORT space (see _add_lane_point for
	# the 4.7 global_canvas_transform story). Compose the editor camera with
	# the team node's global transform so the click lands in the coordinate
	# space add_child expects, then snap to the tile grid.
	var camera := map_root.get_viewport().get_global_canvas_transform()
	var local := LaneLogic.snap_point(
			LaneLogic.viewport_to_node_xform(team_node, camera).affine_inverse() * viewport_pos)

	var building: Node = (load(scene_path) as PackedScene).instantiate()
	# Configure eagerly (not via undo methods): redo re-adds THIS node, and
	# names/metadata must be final before add_child — the Node API dedupes
	# sibling names with "@..." otherwise (scaffold gotcha).
	building.name = BuildingLogic.next_building_name(team_node, base_name)
	building.position = local
	# Metadata keys off the building KIND (base_name), never the minted node
	# name — "tower_2" must still be a tower (that mixup made every second+
	# structure placement silently neutral).
	BuildingLogic.apply_building_meta(building, base_name, team, lane.name)
	# Show the runtime team color in the editor too (the scenes ship blue;
	# Unit.setup_team only recolors at runtime).
	BuildingLogic.apply_editor_team_visuals(building, building.team)

	var undo_redo := get_undo_redo()
	undo_redo.create_action("Place building")
	undo_redo.add_do_method(team_node, "add_child", building)
	undo_redo.add_do_method(building, "set_owner", map_root)
	undo_redo.add_do_reference(building)
	undo_redo.add_undo_method(team_node, "remove_child", building)
	undo_redo.add_undo_method(building, "queue_free")
	undo_redo.commit_action()
	_dock.log_line("Placed '%s' (%s) at %s under buildings/%s (team '%s', subtype '%s'; clicked %s)" % [
		building.name, scene_path.get_file(), local, parent_team, building.team, building.subtype, viewport_pos,
	])
	update_overlays()


# ---------------------------------------------------------------------------
# Tile painting mode (Phase 4): the dock picks WHICH TileMapLayer to paint
# (tiles/ground's layers in the map's draw order, then Walls, then Trees);
# left-click paints the picked tile, right-click erases; both drag; one undo
# step per stroke.
# ---------------------------------------------------------------------------

func _set_tile_mode(active: bool) -> void:
	if _tile_mode == active:
		return
	_tile_mode = active
	if active and _lane_mode:
		_lane_mode = false  # modes are mutually exclusive
		_dock.set_lane_mode_active(false)
	if active and _placement_mode:
		_placement_mode = false
		_dock.set_building_mode_active(false)
	if not active:
		_commit_stroke()
	if _dock != null:
		_dock.set_tile_mode_active(active)  # keep the toggle in sync on Escape
	if active:
		# Same _handles bootstrap as the other modes.
		var map_root := _map_root()
		if map_root != null:
			EditorInterface.edit_node(map_root)
		_dock.refresh_tile_picker()
		# Entering tile mode always rebuilds the list, so record which scene that
		# list now describes; _sync_dock_to_scene only fires on a different one.
		_picker_scene = EditorInterface.get_edited_scene_root()
		var path: String = _dock.selected_layer_path()
		var layer := TileBrush.layer_for_path(map_root, path)
		if layer == null:
			var offered: Array[String] = []
			for entry in TileBrush.paintable_layers(map_root):
				offered.append(String(entry["name"]))
			_dock.log_line(("Paint-tiles ON, but there is no TileMapLayer at '%s' in this scene%s.") % [
					path if path != "" else "(nothing selected)",
					" — it has: " + ", ".join(offered) if not offered.is_empty() else ", no paintable layers"])
		else:
			var guard := TileBrush.walls_guard_message(map_root, _dock.selected_layer_kind(), layer)
			if guard != "":
				_dock.log_line(guard)
			else:
				# Say which tile set this layer answers to: a layer paints the ONE
				# tile set it is named after, so the picker now holds one texture's
				# tiles rather than the whole TileSet's. The two contract layers are
				# the exception and say why (Walls needs both of its team sources).
				var palette: Dictionary = TileBrush.layer_palette(map_root, layer,
						_dock.selected_layer_kind())
				if palette.is_empty():
					_dock.log_line(("Paint-tiles ON: '%s' layer paints its whole TileSet (%s) — gameplay "
							+ "reads this layer by name, so every tile set in it stays paintable. "
							+ "Left-click paints, right-click erases, drag works, Escape exits.") % [
									path, ", ".join(TileBrush.tile_set_names(layer.tile_set))])
				elif int(palette["source_id"]) >= 0:
					_dock.log_line(("Paint-tiles ON: '%s' layer paints only the tile set it is named after "
							+ "— '%s' (%d tiles). Left-click paints, right-click erases, drag works, "
							+ "Escape exits.") % [path, String(palette["name"]), int(palette["tiles"])])
				else:
					# An empty palette already has its own note in refresh_tile_picker,
					# which names the tile sets the layer could be renamed to.
					_dock.log_line(("Paint-tiles ON: '%s' layer — left-click paints, right-click erases, "
							+ "drag works, Escape exits.") % path)
	else:
		_dock.log_line("Paint-tiles OFF.")
	update_overlays()


func _paint_at(viewport_pos: Vector2, erase: bool) -> void:
	var map_root := _map_root()
	if map_root == null:
		return
	var path: String = _dock.selected_layer_path()
	var layer := TileBrush.layer_for_path(map_root, path)
	if layer == null:
		return
	# The layer dropdown is live: it can change while a button is held. Close the
	# stroke so the new layer gets its own undo action AND its own guards, instead
	# of having its cells land inside the action opened for the layer the drag
	# started on. (The runtime editor does this since M7; the two editors now match.)
	if not _stroke.is_empty() and layer != _stroke.get("layer"):
		_commit_stroke()
	var cell_size := TileBrush.cell_size_of(layer)
	if cell_size == Vector2i.ZERO:
		_dock.log_line("The '%s' layer has no TileSet — nothing to paint." % path)
		return
	# Read the picked tile BEFORE the stroke opens: the palette guard below needs
	# its source id, and a refusal must never leave an action open
	# (EditorUndoRedoManager has no cancel_action() either).
	var tile: Dictionary = {} if erase else _dock.selected_tile()
	# An empty pick list — "no tiles" — reads as selected item 0 with nothing behind
	# it, which is a Dictionary with no source_id. Painting with it would reach
	# set_cell(coords, -1, …) and ERASE the layer under a "Paint tiles" label: a
	# left-click destroying ground the author did not ask to remove. Erase passes
	# -1 on purpose; a paint may not.
	if not erase and tile.is_empty():
		_dock.log_line("No tile selected — the picker has nothing for the '%s' layer." % path)
		return
	if _stroke.is_empty():
		# The guard decides by KIND (only the walls layer is guarded; the ground
		# layers share an 8px TileSet and trees are 24px, both legitimately
		# different from tile_size).
		var guard := TileBrush.walls_guard_message(map_root, _dock.selected_layer_kind(), layer)
		if guard != "":
			_dock.log_line(guard)
			return
		# A layer paints the ONE tile set it is named after. The dock's picker
		# lists only that set's tiles, so this catches a tile that arrives anyway
		# — a pick list that has not caught up with the tree, or a stroke built
		# from a pick the caller made itself. Refused before the action opens.
		var palette_guard := TileBrush.tile_refusal_note(map_root, layer,
				_dock.selected_layer_kind(), int(tile.get("source_id", -1)))
		if palette_guard != "":
			_dock.log_line(palette_guard)
			return
		# One undo_redo action per stroke: every cell touched records its
		# previous paint state (see _paint_cell_in_stroke).
		get_undo_redo().create_action("Erase tiles" if erase else "Paint tiles")
		_stroke = {"layer": layer, "erase": erase, "undo": {}}

	var camera := map_root.get_viewport().get_global_canvas_transform()
	var local := TileBrush.viewport_to_local(layer, viewport_pos, camera)
	# The dock's block choice: the full-tile size snaps to whole map tiles
	# (the M3 default behavior); smaller sizes anchor an n x n block at the
	# clicked cell for detail work.
	var cells: Array[Vector2i]
	if _dock.selected_block_is_full_tile():
		cells = TileBrush.paint_cells_for_local(layer, local, int(map_root.tile_size))
	else:
		cells = TileBrush.block_cells(TileBrush.viewport_to_cell(layer, viewport_pos, camera),
				_dock.selected_block_cells())
	var source_id: int = -1 if erase else tile.get("source_id", -1)
	var atlas: Vector2i = Vector2i(-1, -1) if erase else tile.get("atlas_coords", Vector2i(-1, -1))
	var mirror_size := TileBrush.mirror_size_for(layer)

	var undo: Dictionary = _stroke.undo
	for coords in cells:
		_paint_cell_in_stroke(layer, coords, undo, erase, source_id, atlas)
		var mirrored := TileBrush.mirrored_cell(coords, cell_size, mirror_size)
		if mirrored != coords:
			_paint_cell_in_stroke(layer, mirrored, undo, erase, source_id, atlas)
	update_overlays()


# Record the cell's pre-stroke state once, queue its do/undo methods into the
# stroke's action, and apply it immediately so the canvas updates live. The
# undo methods must be real TileMapLayer methods — a Callable to a method the
# object lacks is invalid and UndoRedo errors on every add
# (undo_redo.cpp "!p_callable.is_valid()"), which is what broke undo.
func _paint_cell_in_stroke(layer: TileMapLayer, coords: Vector2i, undo: Dictionary,
		erase: bool, source_id: int, atlas: Vector2i) -> void:
	var key := "%d:%d" % [coords.x, coords.y]
	if undo.has(key):
		return  # already handled this stroke; keep its recorded pre-state
	var state: Dictionary = TileBrush.get_cell_state(layer, coords)
	undo[key] = state
	var er := get_undo_redo()
	if erase:
		er.add_do_method(layer, "erase_cell", coords)
	else:
		er.add_do_method(layer, "set_cell", coords, source_id, atlas, 0)
	if state.get("present", false):
		er.add_undo_method(layer, "set_cell", coords, state.get("source_id", -1),
				state.get("atlas_coords", Vector2i(-1, -1)), state.get("alternative_tile", 0))
	else:
		er.add_undo_method(layer, "erase_cell", coords)
	if erase:
		layer.erase_cell(coords)
	else:
		layer.set_cell(coords, source_id, atlas, 0)


# Commit the active stroke's undo action (button release, mode switch, or
# Escape). Safe to call with no stroke.
func _commit_stroke() -> void:
	if _stroke.is_empty():
		return
	get_undo_redo().commit_action()
	_stroke = {}


# ---------------------------------------------------------------------------
# Layer order: a ground layer's slot among tiles/ground's children IS the map's
# draw order (Godot draws a container's children in tree order) and the .tscn
# saves that order, so Move up / Move down changes the map's look and keeps it.
# Walls and Trees are never movable: gameplay reads them by name (base_map.gd
# @onready, navigation.gd jump points), so their relative order is part of the
# contract. One move is one Ctrl+Z step.
# ---------------------------------------------------------------------------

# TileBrush decides WHETHER a move is legal and WHERE the layer lands —
# layer_move_target() is the same computation move_layer() acts on. The move
# itself is performed by the action's do method, because
# EditorUndoRedoManager.commit_action() EXECUTES the do methods (the dock's other
# edits work exactly this way: _add_lane and _place_building never mutate
# eagerly, they queue add_child/set_owner). Performing it here as well would
# apply it twice.
func _on_layer_move(delta: int) -> void:
	_commit_stroke()  # an open stroke is its own undo step; history order matters
	var map_root := _map_root()
	if map_root == null:
		_dock.log_line("No BaseMap scene is being edited — nothing to reorder.")
		return
	var path: String = _dock.selected_layer_path()
	var target := TileBrush.layer_move_target(map_root, path, delta)
	if target < 0:
		_dock.log_line(("Move %s refused for '%s': only tiles/ground layers reorder, they must exist, "
				+ "and they must not already be at that end. Walls and Trees are contract layers.") % [
						"up" if delta < 0 else "down", path if path != "" else "(nothing selected)"])
		_dock.refresh_tile_picker()  # re-greys the buttons against the real state
		return
	var layer := TileBrush.layer_for_path(map_root, path)
	var container := layer.get_parent()
	# Godot 4.7: a node's slot is `get_index()`. `get_index_in_parent()` does not
	# exist in this build (probed, and pinned by _test_ground_order_watch), and
	# calling it is not a silent null: the failed dynamic call prints a SCRIPT
	# ERROR and aborts this function, so the caller would get UndoRedo's default
	# and the recorded index would be 0 — i.e. "move to the top".
	var original: int = layer.get_index()  # BEFORE the move: this is what undo restores
	# Same index recipe as the runtime editor, same honest limit: it is exact for
	# undoing this dock's own moves in order, and a hand edit of tiles/ground's
	# children in the Scene tree between a move and its Ctrl+Z makes the recorded
	# slot mean something else (Godot clamps an out-of-range index silently rather
	# than erroring). Undoing a hand edit is the editor's own action's job.
	var undo_redo := get_undo_redo()
	undo_redo.create_action("Move layer up" if delta < 0 else "Move layer down")
	undo_redo.add_do_method(container, "move_child", layer, target)
	undo_redo.add_undo_method(container, "move_child", layer, original)
	undo_redo.commit_action()  # executes the do method: the move happens here
	_dock.log_line("%s: tiles/ground slot %d -> %d (one Ctrl+Z step)" % [
			layer.name, original, layer.get_index()])
	# Rebuild the pick list so the dropdown shows the order the move produced and
	# the buttons grey out at either end. The moved layer stays selected because
	# refresh_tile_picker preserves the selection by path.
	_dock.refresh_tile_picker()
	update_overlays()


func _forward_canvas_draw_over_viewport(viewport_control: Control) -> void:
	if not _lane_mode:
		return
	var map_root := _map_root()
	if map_root == null:
		return
	var lane := LaneLogic.target_lane(map_root, _selected_nodes())
	if lane == null:
		return

	# Show the user which lane is live and where its points are. Same
	# viewport->lane transform as the input path (see _add_lane_point), so
	# overlay and clicks agree and the overlay tracks the world when
	# panning/zooming instead of gluing to the editor window.
	var xform := LaneLogic.viewport_to_node_xform(
			lane, lane.get_viewport().get_global_canvas_transform())
	var points := PackedVector2Array()
	for i in lane.get_point_count():
		points.append(xform * lane.get_point_position(i))
	if points.size() >= 2:
		viewport_control.draw_polyline(points, Color(0.3, 0.7, 1.0, 0.9), 2.0)
	for point in points:
		viewport_control.draw_circle(point, 4.0, Color(0.3, 0.7, 1.0, 1.0))


func _map_root() -> Node:
	var root := EditorInterface.get_edited_scene_root()
	if root == null or not (root is BaseMap):
		return null
	return root


func _selected_nodes() -> Array:
	var selection := EditorInterface.get_selection()
	if selection == null:
		return []
	return selection.get_selected_nodes()
