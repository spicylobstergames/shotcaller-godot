extends Node2D

# =============================================================================
# Runtime map editor (map/editor/map_editor.gd)
# =============================================================================
# A scene, not an EditorPlugin: opened from the main menu, it authors maps with
# the dock's three authoring tools (lanes, buildings, tiles — tiles with an
# opt-out "Mirror paint" toggle, M5). M6 put mode choice in the editor's
# top-right mode panel — Lanes (1), Buildings (2), Map (3), Tiles (4), keys 1-4
# select them and Escape or a re-press exits — and folded repositioning INTO the
# two authoring modes instead of a separate Move tool: in Lanes mode a
# right-press grabs and drags a lane point, in Buildings mode a right-press
# grabs and drags a building, each drag one undo action. Tiles keeps its own
# left-paint / right-erase contract, and paints whichever TileMapLayer the Tiles
# panel selects from a list that mirrors the map's own draw order — a new map
# scaffolds one ground layer per texture, and Move layer up/down reorders one
# (also one undo action, and saved with the map because PackedScene saves the
# tree order). The tools share the dock's editor-free logic (lane_logic /
# building_logic / tile_brush_logic / map_scaffold / map_validator, all
# RefCounted). What the dock gets from the editor — UndoRedo, a canvas, a
# selection, click→world math — is rebuilt here: undo_redo := UndoRedo.new(),
# its own Camera2D, an explicit "current tool mode" instead of EditorInterface
# selection, and get_viewport().get_canvas_transform() instead of the editor-only
# get_global_canvas_transform() (identity at runtime).
#
# Godot 4.7 note: UndoRedo (the runtime class) takes a Callable —
# add_do_method(node.method.bind(args)) — the (object, "method", args) form the
# plugin uses belongs to EditorUndoRedoManager and is editor-only. The runtime
# editor therefore binds every do/undo action.
#
# Maps are saved through map_store.gd into user://maps/ and Play boots one as
# player blue vs enemy red via WorldState's "pending_map" handoff.
# =============================================================================

const Scaffold = preload("res://addons/map_editor/map_scaffold.gd")
const Validator = preload("res://addons/map_editor/map_validator.gd")
const LaneLogic = preload("res://addons/map_editor/lane_logic.gd")
const BuildingLogic = preload("res://addons/map_editor/building_logic.gd")
const TileBrush = preload("res://addons/map_editor/tile_brush_logic.gd")
const MapStore = preload("res://map/editor/map_store.gd")
const EditorUI = preload("res://map/editor/editor_ui.gd")
const LaneOverlay = preload("res://map/editor/lane_overlay.gd")

const GAME_SCENE := "res://game.tscn"
const DEFAULT_LANE_COLOR := Color(1, 1, 1, 0.196078)
const FALLBACK_MAP_SIZE := Vector2(1056, 1056)
# How close a right-press must land on a lane point, or on the SELECTION
# FOOTPRINT of a building (see _buildings_pick), to grab it. Measured in
# VIEWPORT pixels so the pick reach stays stable at any zoom level; a
# building's footprint is scaled into viewport space by the same factor.
const MOVE_PICK_RADIUS := 48.0

# Typed on purpose: the tool getters (ui.selected_tile(), lane_overlay.lane) are
# checked against their scripts at parse time instead of failing at runtime.
@onready var camera: Camera2D = $EditorCamera
@onready var map_holder: Node2D = $MapHolder
@onready var lane_overlay: LaneOverlay = $LaneOverlay
@onready var ui: EditorUI = $UILayer/EditorUI

var map_root: Node2D = null
var undo_redo := UndoRedo.new()
var mode := ""  # "", "lane", "building", "map", "tile"  ("map" is UI-only)
var _stroke: Dictionary = {}  # {"layer": TileMapLayer, "erase": bool, "undo": {}}
# The active right-press drag of the current tool mode: {"kind": "lane"|
# "building", "node", "index": int (lane points), "orig": Vector2 (the node-local
# start position), "grab_offset": Vector2 (buildings only: orig minus the press
# point, so a footprint grab does not jump the origin under the cursor).
# One drag is exactly one undo action; no motion = no history entry.
# Lanes mode drags lane points only, Buildings mode buildings only.
var _drag: Dictionary = {}

# Editor-only visibility bookkeeping: hidden flags are serialized into the
# .tscn, so anything the editor hides must be remembered and put back before
# packing (see _hide_for_editing / _restore_for_save).
var _editor_hidden: Array = []  # [{"node": Node, "visible": bool}]


func _ready() -> void:
	_connect_ui()
	# M6 boot state: Map mode, so the file controls are what the author sees
	# first (New map / Open). A tool mode is opt-in from the mode panel or keys.
	_set_mode("map")
	camera.make_current()
	ui.set_map_root(null)
	ui.log_line("New map or Open a saved map.")


func _connect_ui() -> void:
	ui.new_map_requested.connect(_on_new_map)
	ui.open_map_requested.connect(_on_open_map)
	ui.save_map_requested.connect(_on_save_map)
	ui.delete_map_requested.connect(_on_delete_map)
	ui.validate_requested.connect(_on_validate)
	ui.play_requested.connect(_on_play)
	ui.exit_requested.connect(_on_exit)
	# ONE mode signal for all four modes (M6): the mode name, or "" to deselect.
	ui.mode_requested.connect(_set_mode)
	ui.new_lane_requested.connect(_on_new_lane)
	ui.lane_selected.connect(_sync_overlay)
	ui.undo_requested.connect(undo)
	ui.redo_requested.connect(redo)
	# Reorder the selected ground layer in the map's draw order (-1 up, +1 down).
	ui.layer_move_requested.connect(_on_layer_move)


# ---------------------------------------------------------------------------
# Map install / replace
# ---------------------------------------------------------------------------

# One map at a time: the editor edits what map_root points at, and installing a
# new one drops the old one (unsaved edits go with it).
func _install_map(map: Node2D, display_name := "untitled") -> void:
	if map == null:
		return
	_commit_pending()
	# M6: an active TOOL mode drops on map install (the thing it was editing is
	# gone), but the UI-only Map mode stays lit so Open/Save/New remain visible.
	if mode in ["lane", "building", "tile"]:
		_set_mode("")

	var old := map_root
	if old != null and is_instance_valid(old):
		map_holder.remove_child(old)
		old.queue_free()

	map_holder.add_child(map)
	map_root = map
	# Owner assignment before painting: TileBrush.mirror_size_for() reads
	# layer.get_owner() as BaseMap, and save-time packing serializes only owned
	# nodes. (A loaded .tscn already owns its subtree; a fresh scaffold does not.)
	MapStore.own_tree(map, map)
	_sync_building_selection(map)
	_sync_building_team_visuals(map)
	_hide_for_editing(map)
	undo_redo.clear_history()

	lane_overlay.lane = null
	ui.set_map_root(map)
	ui.set_map_name(display_name)
	ui.refresh_lanes()
	ui.refresh_map_list()
	camera.frame_map(_map_size(map), get_viewport_rect().size)

	ui.log_line("Editing %s" % display_name)
	lane_overlay.queue_redraw()


func _map_size(map: Node) -> Vector2:
	var raw = map.get("size")
	return raw if raw is Vector2 else FALLBACK_MAP_SIZE


# BaseMap.tile_size (the map-tile grid the gameplay systems use), with the
# dock's 64px fallback for a map root that has no such export.
func _map_tile_px() -> int:
	if map_root == null:
		return 64
	var raw = map_root.get("tile_size")
	if (raw is int or raw is float) and raw > 0:
		return int(raw)
	return 64


# ---------------------------------------------------------------------------
# Editor-only visibility (fog is black-at-rest, HUD labels are runtime chrome,
# zoom_out_sprite is the minimap's render target)
# ---------------------------------------------------------------------------

func _hide_node(node: Node) -> void:
	if node == null:
		return
	_editor_hidden.append({"node": node, "visible": node.visible})
	node.hide()


func _hide_for_editing(map: Node) -> void:
	_editor_hidden.clear()
	_hide_node(map.get_node_or_null("fog"))
	_hide_node(map.get_node_or_null("zoom_out_sprite"))
	var buildings := map.get_node_or_null("buildings")
	if buildings == null:
		return
	for team in buildings.get_children():
		for building in team.get_children():
			_hide_node(building.get_node_or_null("hud"))


func _restore_for_save() -> void:
	for entry in _editor_hidden:
		# Untyped on purpose: an entry's node can be FREED while hidden (a
		# building undone away after its hud was recorded). A typed read would
		# raise "Trying to assign invalid previously freed instance" and abort
		# the loop on the first stale entry, leaving LATER entries' hidden flags
		# active for the pack — the leak this restore exists to prevent.
		var node = entry["node"]
		if node != null and is_instance_valid(node):
			node.visible = entry["visible"]
	_editor_hidden.clear()


func _hide_again_after_save() -> void:
	_hide_for_editing(map_root)


# ---------------------------------------------------------------------------
# File and session requests
# ---------------------------------------------------------------------------

func _on_new_map() -> void:
	_install_map(Scaffold.new().build_map(), "untitled")


func _on_open_map(map_name: String) -> void:
	if map_name == "":
		ui.log_line("REFUSED: select a saved map first.")
		return
	var map = MapStore.load_map(map_name)
	if map == null or not (map is Node2D):
		ui.log_line("REFUSED: could not open user://maps/%s.tscn." % MapStore.sanitize_name(map_name))
		return
	_install_map(map, map_name)


func _on_save_map() -> void:
	if map_root == null:
		ui.log_line("REFUSED: nothing to save. New map first.")
		return
	_commit_pending()
	var err := _save_current_map()
	if err == OK:
		ui.log_line("Saved %s (%s)" % [MapStore.path_for(ui.map_name()),
				ProjectSettings.globalize_path(MapStore.path_for(ui.map_name()))])
	else:
		ui.log_line("SAVE FAILED: %s (%s)" % [error_string(err), MapStore.path_for(ui.map_name())])
	# Validation reports the saved map's problems but never undoes the save.
	_log_problems(Validator.new().validate(map_root))
	ui.refresh_map_list()
	ui.set_map_name(MapStore.sanitize_name(ui.map_name()))


func _on_delete_map(map_name: String) -> void:
	# Same guard as Open: with nothing selected the store would sanitize "" into
	# its fallback name and delete whoever happens to be saved as "map".
	if map_name == "":
		ui.log_line("REFUSED: select a saved map to delete.")
		return
	var err := MapStore.delete_map(map_name)
	if err == OK:
		ui.log_line("Deleted %s" % MapStore.path_for(map_name))
	elif err == ERR_FILE_NOT_FOUND:
		ui.log_line("REFUSED: no saved map named '%s'." % MapStore.sanitize_name(map_name))
	else:
		ui.log_line("DELETE FAILED: %s" % error_string(err))
	ui.refresh_map_list()


func _on_validate() -> void:
	if map_root == null:
		ui.log_line("REFUSED: nothing to validate. New map first.")
		return
	_commit_pending()
	var problems: Array = Validator.new().validate(map_root)
	if problems.is_empty():
		ui.log_line("Validation: no problems.")
		return
	_log_problems(problems)


func _on_exit() -> void:
	_commit_pending()
	get_tree().change_scene_to_file(GAME_SCENE)


func _on_play() -> void:
	if map_root == null:
		ui.log_line("REFUSED: nothing to play. New map first.")
		return
	_commit_pending()
	var problems: Array = Validator.new().validate(map_root)
	_log_problems(problems)
	for problem in problems:
		if problem.get("level", "") == "error":
			ui.log_line("PLAY REFUSED: fix the validation errors above first.")
			return
	var err := _save_current_map()
	if err != OK:
		ui.log_line("PLAY REFUSED: save failed (%s)." % error_string(err))
		return
	# The handoff: game.gd's _ready sees pending_map and boots this map as
	# blue vs red instead of showing the main menu.
	WorldState.set_state("pending_map", MapStore.path_for(ui.map_name()))
	ui.log_line("Playing %s as blue vs red." % MapStore.path_for(ui.map_name()))
	get_tree().change_scene_to_file(GAME_SCENE)


# The visibility-safe save path (restore hidden chrome, pack, hide it again) so
# a saved map never carries the editor's hidden flags into the .tscn.
func _save_current_map() -> int:
	_restore_for_save()
	var err := MapStore.save_map(map_root, ui.map_name())
	_hide_again_after_save()
	return err


func _log_problems(problems: Array) -> void:
	for level in ["error", "warning"]:
		for problem in problems:
			if problem.get("level", "") == level:
				ui.log_line("%s: %s" % [level.to_upper(), problem.get("message", "")])


# ---------------------------------------------------------------------------
# Input: camera first (it never competes with the tools), then shortcuts, then
# the active tool. _unhandled_input because the UI Controls must get first
# refusal on their own clicks.
# ---------------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if camera.handle_input(event):
		get_viewport().set_input_as_handled()
		return

	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE and mode != "":
			_set_mode("")
			get_viewport().set_input_as_handled()
			return
		if event.ctrl_pressed and event.keycode == KEY_Z:
			undo()
			get_viewport().set_input_as_handled()
			return
		if event.ctrl_pressed and event.keycode == KEY_Y:
			redo()
			get_viewport().set_input_as_handled()
			return
		# M6 mode shortcuts. The guards are here so the behavior is deterministic
		# even though a focused Control normally eats its keys before they get
		# to _unhandled_input: the map NAME field must accept typed digits, and
		# only a bare main-row 1-4 selects a mode (no numpad, no modifiers).
		# Re-pressing the key of the active mode deselects to no tool.
		var focused := get_viewport().gui_get_focus_owner()
		if not (focused is LineEdit) and not event.ctrl_pressed \
				and not event.alt_pressed and not event.meta_pressed \
				and EditorUI.MODE_KEYS.has(event.keycode):
			var target: String = EditorUI.MODE_KEYS[event.keycode]
			_set_mode("" if target == mode else target)
			get_viewport().set_input_as_handled()
			return

	if mode == "" or map_root == null:
		return
	if mode == "lane":
		_handle_lane_input(event)
		_handle_drag_input(event, "lane")
	elif mode == "building":
		_handle_building_input(event)
		_handle_drag_input(event, "building")
	elif mode == "tile":
		_handle_tile_input(event)
	# "map" mode routes NO canvas clicks: its file buttons act through the panel
	# signals, so the canvas stays inert while Map mode is lit.


func _set_mode(new_mode: String) -> void:
	if new_mode == mode:
		return
	_commit_pending()
	var previous := mode
	mode = new_mode
	if previous != "":
		ui.set_mode_active(previous, false)
	if mode != "":
		ui.set_mode_active(mode, true)
	if mode == "tile":
		ui.refresh_tile_picker()
		_log_tile_palette()
	# The overlay only mirrors the lane tool; entering lane mode makes it follow
	# the dropdown at once, leaving it hides it again.
	_sync_overlay(ui.selected_lane_name())


func undo() -> void:
	_commit_pending()
	undo_redo.undo()
	_refresh_after_change()


func redo() -> void:
	_commit_pending()
	undo_redo.redo()
	_refresh_after_change()


func _refresh_after_change() -> void:
	ui.refresh_lanes()
	ui.refresh_tile_picker()
	_sync_overlay(ui.selected_lane_name())


# Say what Tiles mode is about to paint with. A layer paints the ONE tile set it is
# named after, so entering the mode is the moment an author needs to know which set
# the selected layer answers to — the picker is now one texture's tiles, not the
# whole TileSet's. The two contract layers are the exception and say why: gameplay
# reads them by name, and Walls needs BOTH of its team sources to paint both teams.
# An empty palette is left to editor_ui's own note, which names the tile sets to
# rename the layer to.
func _log_tile_palette() -> void:
	if map_root == null:
		return
	var path := ui.selected_layer_path()
	var layer := TileBrush.layer_for_path(map_root, path)
	if layer == null:
		return  # the picker already reads "no layers"
	var palette: Dictionary = TileBrush.layer_palette(map_root, layer, ui.selected_layer_kind())
	if palette.is_empty():
		ui.log_line(("Tiles mode: '%s' paints its whole TileSet (%s) — gameplay reads this layer by "
				+ "name, so every tile set in it stays paintable.") % [path,
						", ".join(TileBrush.tile_set_names(layer.tile_set))])
		return
	if int(palette["source_id"]) < 0:
		return
	ui.log_line(("Tiles mode: '%s' paints only the tile set it is named after — '%s' (%d tiles).") % [
			path, String(palette["name"]), int(palette["tiles"])])


func _sync_overlay(lane_name: String) -> void:
	var lane: Line2D = null
	if mode == "lane" and map_root != null and lane_name != "":
		var found = map_root.get_node_or_null("lanes/" + lane_name)
		if found is Line2D:
			lane = found
	lane_overlay.lane = lane
	lane_overlay.queue_redraw()


# Viewport click -> node-local point, via the RUNTIME canvas transform (the
# editor's get_global_canvas_transform() is identity here). Callers pass a
# CanvasItem (a lane or a buildings/<team> node); place_target is typed Node.
func _local_point(node: Node, viewport_pos: Vector2) -> Vector2:
	var item := node as CanvasItem
	if item == null:
		return LaneLogic.snap_point(viewport_pos)
	var canvas := get_viewport().get_canvas_transform()
	return LaneLogic.snap_point(LaneLogic.viewport_to_node_xform(item, canvas).affine_inverse() * viewport_pos)


# ---------------------------------------------------------------------------
# Lane tool
# ---------------------------------------------------------------------------

func _handle_lane_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var click := event as InputEventMouseButton
	if click.button_index != MOUSE_BUTTON_LEFT or not click.pressed:
		return
	var lane := _selected_lane()
	if lane == null:
		return
	var local := _local_point(lane, click.position)
	var index := LaneLogic.insertion_index(lane, local)
	undo_redo.create_action("Add lane point")
	undo_redo.add_do_method(lane.add_point.bind(local, index))
	undo_redo.add_undo_method(lane.remove_point.bind(index))
	undo_redo.commit_action()
	lane_overlay.queue_redraw()
	get_viewport().set_input_as_handled()


func _selected_lane() -> Line2D:
	var lane_name := ui.selected_lane_name()
	if lane_name == "":
		ui.log_line("REFUSED: no lane selected. New lane first.")
		return null
	var found = map_root.get_node_or_null("lanes/" + lane_name)
	if not (found is Line2D):
		ui.log_line("REFUSED: lane '%s' is not in this map." % lane_name)
		return null
	return found


func _on_new_lane() -> void:
	if map_root == null:
		ui.log_line("REFUSED: create a map first.")
		return
	var lanes_node := map_root.get_node_or_null("lanes")
	if lanes_node == null:
		ui.log_line("REFUSED: this map has no lanes node.")
		return
	var lane := Line2D.new()
	# Named before add_child so Node's sibling-name dedup does not mint
	# "mid6"/"lane2" behind the validator's back.
	lane.name = LaneLogic.next_lane_name(lanes_node)
	lane.default_color = DEFAULT_LANE_COLOR
	undo_redo.create_action("New lane")
	undo_redo.add_do_method(lanes_node.add_child.bind(lane))
	undo_redo.add_do_method(lane.set_owner.bind(map_root))
	undo_redo.add_do_reference(lane)
	undo_redo.add_undo_method(lanes_node.remove_child.bind(lane))
	undo_redo.add_undo_method(lane.queue_free)
	undo_redo.commit_action()
	ui.refresh_lanes()
	ui.select_lane(lane.name)
	_sync_overlay(lane.name)
	ui.log_line("Created lane '%s'." % lane.name)


# ---------------------------------------------------------------------------
# Building tool
# ---------------------------------------------------------------------------

func _handle_building_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var click := event as InputEventMouseButton
	if click.button_index != MOUSE_BUTTON_LEFT or not click.pressed:
		return
	_place_building(click.position)
	get_viewport().set_input_as_handled()


func _place_building(viewport_pos: Vector2) -> void:
	var scene_path := ui.selected_building_scene()
	if scene_path == "":
		ui.log_line("REFUSED: no building scene selected.")
		return
	var team := ui.selected_team()
	var base_name := BuildingLogic.building_base_name(scene_path)
	# parent_team is the DIRECTORY to place into; team is the METADATA team.
	# They differ for neutrals, which live in whichever team directory exists.
	var parent_team := team
	if team == "neutral":
		parent_team = BuildingLogic.neutral_host_team(map_root)
		if parent_team == "":
			ui.log_line("REFUSED: neutral buildings need a buildings/blue or buildings/red directory.")
			return
	if not BuildingLogic.is_placement_allowed(base_name, team):
		ui.log_line("REFUSED: %s is a team structure and cannot be placed as neutral." % base_name)
		return
	var team_node := BuildingLogic.place_target(map_root, parent_team)
	if team_node == null:
		ui.log_line("REFUSED: this map has no buildings/%s directory." % parent_team)
		return
	var lane_name := ui.selected_lane_name()
	if lane_name == "":
		ui.log_line("REFUSED: select a lane first (its name is the building's subtype).")
		return
	var scene = load(scene_path)
	if not (scene is PackedScene):
		ui.log_line("REFUSED: %s is not a loadable scene." % scene_path)
		return
	var building: Node = (scene as PackedScene).instantiate()
	if building == null:
		ui.log_line("REFUSED: %s could not be instantiated." % scene_path)
		return

	# Metadata BEFORE add_child (sibling-name dedup) and keyed on the KIND,
	# never on the minted node name.
	building.name = BuildingLogic.next_building_name(team_node, base_name)
	building.position = _local_point(team_node, viewport_pos)
	BuildingLogic.apply_building_meta(building, base_name, team, lane_name)
	var applied_team = building.get("team")
	BuildingLogic.apply_editor_team_visuals(building, applied_team if applied_team is String else team)

	undo_redo.create_action("Place building")
	undo_redo.add_do_method(team_node.add_child.bind(building))
	undo_redo.add_do_method(building.set_owner.bind(map_root))
	undo_redo.add_do_reference(building)
	undo_redo.add_undo_method(team_node.remove_child.bind(building))
	undo_redo.add_undo_method(building.queue_free)
	undo_redo.commit_action()
	# A freshly placed building has to be grabbable by the same footprint rules
	# as the pre-placed ones (its selection data arrives with the scene, not
	# with a spawn call).
	_sync_one_building_selection(building)
	# Consistent with _hide_for_editing so save-time restore finds it.
	_hide_node(building.get_node_or_null("hud"))

	ui.log_line("Placed %s as %s at %s -> buildings/%s/%s (subtype %s)" % [
		base_name, team, building.position, parent_team, building.name, lane_name])


# ---------------------------------------------------------------------------
# Tile tool (one undo action per press-drag-release stroke)
# ---------------------------------------------------------------------------

func _handle_tile_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var click := event as InputEventMouseButton
		if click.button_index == MOUSE_BUTTON_LEFT:
			if click.pressed:
				_paint_at(click.position, false)
			else:
				_commit_pending()
			get_viewport().set_input_as_handled()
			return
		if click.button_index == MOUSE_BUTTON_RIGHT:
			if click.pressed:
				_paint_at(click.position, true)
			else:
				_commit_pending()
			get_viewport().set_input_as_handled()
			return
	elif event is InputEventMouseMotion:
		if _stroke.is_empty():
			return
		var erase: bool = _stroke.get("erase", false)
		var held := MOUSE_BUTTON_MASK_RIGHT if erase else MOUSE_BUTTON_MASK_LEFT
		if not (event.button_mask & held):
			# The release was eaten by the UI panel: end the stroke rather than
			# paint on every later mouse move.
			_commit_pending()
			return
		_paint_at(event.position, erase)
		get_viewport().set_input_as_handled()


# ---------------------------------------------------------------------------
# Layer order: a ground layer's slot among tiles/ground's children IS the map's
# draw order (Godot draws a container's children in tree order), so Move layer
# up/down is a draw-order edit — and PackedScene saves that tree order, which is
# how an author's arrangement survives save/load through map_store.gd. Walls and
# Trees are never offered: gameplay reads them by name (base_map.gd @onready,
# navigation.gd jump points) and their relative order is part of the map's look.
# ---------------------------------------------------------------------------

# TileBrush decides WHETHER a move is legal and WHERE the layer lands
# (layer_move_target is the same computation move_layer acts on); the move itself
# is performed by the action's do Callable, because the runtime UndoRedo executes
# its do Callables at commit_action() — the same reason a stroke applies its own
# ops. Performing it here too would move the layer twice. The pair is exactly
# reversible: do = move to the neighbour's index, undo = move back to the index
# the layer had before.
#
# INDICES are exact here because nothing in this editor changes tiles/ground's
# CHILDREN — it paints cells and reorders layers, never adds or removes a layer —
# so the only way to disturb the recorded slot is to undo actions out of order.
# (The Godot dock has the same recipe and the same caveat; there a hand edit in the
# Scene tree dock between a move and its Ctrl+Z lands the layer on whatever slot the
# recorded number points at now, and Godot clamps an out-of-range index silently —
# probe: move_child(A, 3) among 3 children appends with no error.)
func _on_layer_move(delta: int) -> void:
	_commit_pending()
	if map_root == null:
		ui.log_line("REFUSED: no map to reorder.")
		return
	var path := ui.selected_layer_path()
	var target := TileBrush.layer_move_target(map_root, path, delta)
	if target < 0:
		ui.log_line(("REFUSED: '%s' cannot move %s — only the tiles/ground layers reorder, "
				+ "and only when they are not already at that end.") % [
						path if path != "" else "no layer", "up" if delta < 0 else "down"])
		return
	var layer := TileBrush.layer_for_path(map_root, path)
	var container := layer.get_parent()
	var original := layer.get_index()  # BEFORE the move: this is what undo restores
	undo_redo.create_action("Move layer up" if delta < 0 else "Move layer down")
	undo_redo.add_do_method(container.move_child.bind(layer, target))
	undo_redo.add_undo_method(container.move_child.bind(layer, original))
	undo_redo.commit_action()  # executes the do Callable: the move happens here
	ui.log_line("%s: tiles/ground slot %d -> %d" % [layer.name, original, layer.get_index()])
	# Re-reads the pick list so the dropdown shows the new order and the Move
	# buttons grey out correctly at either end; it keeps this layer selected.
	ui.refresh_tile_picker()


# ---------------------------------------------------------------------------
# Right-click move (M6): Lanes mode drags lane points, Buildings mode drags
# buildings. One undo action per drag; the left button stays the tool's own
# add/place action.
# ---------------------------------------------------------------------------

# The old "Move things" handler with LEFT → RIGHT and a kind. A left click is
# NOT consumed here: it belongs to the lane/building handler that ran first.
func _handle_drag_input(event: InputEvent, kind: String) -> void:
	if event is InputEventMouseButton:
		var click := event as InputEventMouseButton
		if click.button_index != MOUSE_BUTTON_RIGHT:
			return
		if click.pressed:
			_grab_move_target(click.position, kind)
		else:
			_commit_pending()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseMotion:
		if _drag.is_empty():
			return
		# Same guard as tile strokes: if the release was eaten by the UI panel,
		# end the drag instead of moving on every later mouse move.
		if not (event.button_mask & MOUSE_BUTTON_MASK_RIGHT):
			_commit_pending()
			return
		_drag_move(event.position)
		get_viewport().set_input_as_handled()


# Grab the NEAREST draggable thing of THIS MODE's kind under the cursor, in
# viewport pixels: in Lanes mode any lane point under lanes/, in Buildings mode
# any building under buildings/<team>/ (the scaffold's pre-placed
# castle/barracks included). Kind scoping is the M6 owner decision: a Lanes-mode
# right-press never grabs a building and a Buildings-mode one never grabs a lane
# point. Position-only: names, team metadata, subtypes and point counts never
# change; re-parenting is out of scope (M5 fixed decision 3). What the pick
# MEASURES is the thing's own reach - a lane point, or a building's selection
# footprint - so the grab follows what the author sees, and a press that misses
# says by how much instead of doing nothing.
func _grab_move_target(viewport_pos: Vector2, kind: String) -> void:
	var best: Dictionary = {}
	if kind == "lane":
		_lanes_pick(viewport_pos, best)
	elif kind == "building":
		_buildings_pick(viewport_pos, best)
	if best.is_empty():
		return
	if best.get("distance", INF) > MOVE_PICK_RADIUS:
		# The silent refusal read as "right-click is broken": name the nearest
		# thing of this kind and the reach, both in the same viewport pixels the
		# pick compared. Same gate for both kinds, same wording shape.
		ui.log_line("Nearest %s is %.0f px away - right-click within %.0f px to grab it." % [
				"lane point" if kind == "lane" else "building",
				float(best.get("distance", 0.0)), MOVE_PICK_RADIUS])
		return
	# NO UndoRedo call at grab, on purpose: a press may be released without any
	# motion, and the runtime UndoRedo has NO cancel_action() to abandon an open
	# action (the exact windowed crash this rework removed — only the editor's
	# EditorUndoRedoManager can discard). The original position rides in _drag,
	# and the single action is created at commit when both endpoints are known.
	if best.get("kind") == "lane":
		# The scaffold hides the lanes node by design; while a lane point is
		# dragged the overlay shows that lane so the author sees the thing
		# they are dragging (the lane mode's own overlay rules are untouched).
		lane_overlay.lane = best.get("node")
		lane_overlay.queue_redraw()
	ui.log_line("Grabbed %s (drag to move; release to commit)." % _node_label(
			best.get("node"), int(best.get("index", -1))))
	if best.get("kind") == "building":
		# A footprint grab may land on the art or the selection ring, far from
		# the origin _drag_move snaps. Remember how far from the origin the press
		# landed so the first motion keeps the building where the author grabbed
		# it instead of teleporting its origin under the cursor. Lane drags are
		# untouched: a lane point IS its own position.
		var grabbed: Node2D = best.get("node") as Node2D
		var grabbed_team: CanvasItem = grabbed.get_parent() as CanvasItem
		if grabbed_team != null:
			var press_local: Vector2 = LaneLogic.viewport_to_node_xform(
					grabbed_team, get_viewport().get_canvas_transform()).affine_inverse() * viewport_pos
			best["grab_offset"] = grabbed.position - press_local
	_drag = best


# Nearest lane point within reach: lane-local points projected through the
# runtime canvas transform, compared in viewport space on purpose so zoom
# cannot change which thing is nearest.
func _lanes_pick(viewport_pos: Vector2, best: Dictionary) -> void:
	var lanes_node := map_root.get_node_or_null("lanes")
	if lanes_node == null:
		return
	for lane in lanes_node.get_children():
		if not (lane is Line2D):
			continue
		var xform := LaneLogic.viewport_to_node_xform(lane, get_viewport().get_canvas_transform())
		for i in (lane as Line2D).get_point_count():
			var point_viewport: Vector2 = xform * (lane as Line2D).get_point_position(i)
			var distance := point_viewport.distance_to(viewport_pos)
			if distance < best.get("distance", INF):
				best["kind"] = "lane"
				best["node"] = lane
				best["index"] = i
				best["orig"] = (lane as Line2D).get_point_position(i)
				best["distance"] = distance


# The game already knows how big a unit is to a CLICK: Collisions.setup() is
# the loader the game itself uses at spawn, and it copies collisions/select's
# position + circle radius into unit.selection_position / unit.selection_radius,
# which is exactly what in-game click-select reads (utils/util.gd
# click_distance(), controls/selection.gd). setup() is a pure data copy - no
# quadtree, no WorldState write, no map_manager - so the editor may run it on
# its own copy of a map without touching gameplay. Selection data is filled in
# when a map is installed (_install_map) and when a building is placed, which
# is how every building enters this editor; picking only reads the fields.
func _sync_building_selection(map: Node) -> void:
	if map == null:
		return
	var buildings_node: Node = map.get_node_or_null("buildings")
	if buildings_node == null:
		return
	for team in buildings_node.get_children():
		for building in team.get_children():
			_sync_one_building_selection(building)


func _sync_one_building_selection(building: Node) -> void:
	# Not a Unit-derived building (no selection fields to fill): skip.
	if building.get("selection_radius") == null:
		return
	Collisions.setup(building)


# Team COLOR, rebuilt from the saved `team` on install — the sibling of
# _sync_building_selection, for the same reason: the sprite animation that IS
# the color does not survive this editor's save path. PackedScene.pack() writes
# overrides for nodes the packed root OWNS, and a building instance's internal
# sprites belong to the instance, so nothing under buildings/<team>/<name>/…
# is written (measured on 4.7.2: an animation/visible/z_index change on a
# grandchild is lost across save+reload; only the instance ROOT's
# position/team/subtype survive). The shipping maps carry red/neutral sprites in
# their files because they were authored in the Godot editor, which tracks
# instance overrides; the scaffold and placed buildings cannot. So `team` on the
# instance root is the durable truth and the preview is re-derived from it, the
# same mapping Unit.setup_team applies when the game boots.
func _sync_building_team_visuals(map: Node) -> void:
	if map == null:
		return
	var buildings_node: Node = map.get_node_or_null("buildings")
	if buildings_node == null:
		return
	for team_dir in buildings_node.get_children():
		for building in team_dir.get_children():
			var stored_team: Variant = building.get("team")
			var fallback: Variant = team_dir.get("name")
			BuildingLogic.apply_editor_team_visuals(building,
					stored_team if stored_team is String else str(fallback))


# Selection data, read defensively: an editor map can hold a Node2D that is not
# a Unit, and Unit's own defaults are untyped (int) until setup() runs.
func _selection_offset(node: Node) -> Vector2:
	var raw: Variant = node.get("selection_position")
	if raw is Vector2:
		return raw as Vector2
	return Vector2.ZERO


func _selection_radius(node: Node) -> float:
	var raw: Variant = node.get("selection_radius")
	if raw is float:
		return raw as float
	if raw is int:
		return float(raw)
	return 0.0


# Nearest building under buildings/<team>, measured against its SELECTION
# FOOTPRINT, not its origin: a tower's selection circle (radius 45) is centred
# 20px above the node origin and its art reaches ~68px above it, so a
# distance-to-origin pick could only ever grab a spot near the origin. That is
# why right-clicking the visible body of a zoomed-in building did nothing. The
# stored position stays the node origin, so dragging and 64px snapping behave
# exactly as before.
func _buildings_pick(viewport_pos: Vector2, best: Dictionary) -> void:
	var buildings_node := map_root.get_node_or_null("buildings")
	if buildings_node == null:
		return
	for team in buildings_node.get_children():
		var team_item := team as CanvasItem
		if team_item == null:
			continue
		var xform := LaneLogic.viewport_to_node_xform(team_item, get_viewport().get_canvas_transform())
		var scale := absf(xform.get_scale().x)
		for building in team.get_children():
			var node := building as Node2D
			if node == null:
				continue
			var footprint_center: Vector2 = xform * (node.position + _selection_offset(node))
			var footprint_radius: float = maxf(0.0, _selection_radius(node) * scale)
			# Distance to the footprint EDGE, floored at 0: pressing inside the
			# selection circle is a hit, pressing outside it must still land
			# within the pick budget. Same viewport space as the lane pick, so
			# zoom cannot change which thing is nearest.
			var distance := maxf(0.0, footprint_center.distance_to(viewport_pos) - footprint_radius)
			if distance < best.get("distance", INF):
				best["kind"] = "building"
				best["node"] = building
				best["index"] = -1
				best["orig"] = node.position
				best["distance"] = distance


# Live drag: viewport click -> node-local point, snapped to the 64px grid
# (placement snaps the same way, so a moved thing lands where a fresh one
# would have).
func _drag_move(viewport_pos: Vector2) -> void:
	var node = _drag.get("node")
	if node == null or not is_instance_valid(node):
		_commit_pending()
		return
	var canvas := get_viewport().get_canvas_transform()
	if _drag.get("kind") == "lane":
		var lane := node as Line2D
		var local := LaneLogic.snap_point(
				LaneLogic.viewport_to_node_xform(lane, canvas).affine_inverse() * viewport_pos)
		lane.set_point_position(int(_drag.get("index", -1)), local)
		lane_overlay.queue_redraw()
	else:
		var team = node.get_parent()
		var press_local: Vector2 = LaneLogic.viewport_to_node_xform(
				team as CanvasItem, canvas).affine_inverse() * viewport_pos
		# The offset the grab recorded (Vector2.ZERO for an origin press, and for
		# every lane drag): the point that was grabbed follows the cursor, while
		# the snap still runs on the ORIGIN, so a moved building lands on the
		# same 64px grid a freshly placed one would.
		var grab_offset: Vector2 = _drag.get("grab_offset", Vector2.ZERO)
		var local := LaneLogic.snap_point(press_local + grab_offset)
		(node as Node2D).set("position", local)


func _paint_at(viewport_pos: Vector2, erase: bool) -> void:
	var path := ui.selected_layer_path()
	var layer := TileBrush.layer_for_path(map_root, path)
	if layer == null:
		# Covers an empty map (the picker reads "no layers") and a hand-made map
		# with a node under tiles/… that is not a TileMapLayer.
		ui.log_line("REFUSED: no TileMapLayer at '%s'." % path)
		return
	# The layer dropdown is live: it can change while a button is held. Close the
	# stroke so the new layer gets its own undo action and its own walls guard
	# instead of silently bypassing both mid-drag.
	if not _stroke.is_empty() and layer != _stroke.get("layer"):
		_commit_pending()
	var cell_size := TileBrush.cell_size_of(layer)
	if cell_size == Vector2i.ZERO:
		ui.log_line("REFUSED: the '%s' TileSet has no cell size." % path)
		return
	# Erase needs no tile; painting does. Checked before the stroke opens so a
	# misconfigured picker never leaves an empty undo action hanging.
	var tile: Dictionary = {} if erase else ui.selected_tile()
	if not erase and tile.is_empty():
		ui.log_line("No tile selected — the picker has nothing for the '%s' layer." % path)
		return

	if _stroke.is_empty():
		# The guard decides by KIND (only the walls layer is guarded — the ground
		# layers all share an 8px TileSet, trees are 24px, and both legitimately
		# differ from tile_size).
		var guard := TileBrush.walls_guard_message(map_root, ui.selected_layer_kind(), layer)
		if guard != "":
			ui.log_line(guard)
			return
		# A layer paints the ONE tile set it is named after. The picker lists only
		# that set's tiles, so this is the guard for a tile that arrives anyway —
		# a pick list that has not caught up with the tree, or a stroke built by a
		# caller that picked a tile itself. Same shape as the walls guard: refuse
		# BEFORE the stroke opens, so a refused stroke never becomes an undo step.
		var palette_guard := TileBrush.tile_refusal_note(map_root, layer,
				ui.selected_layer_kind(), int(tile.get("source_id", -1)))
		if palette_guard != "":
			ui.log_line(palette_guard)
			return
		# The UndoRedo action is NOT opened here: it is created at commit. The
		# runtime UndoRedo has no cancel_action() (editor-only API), so a stroke
		# that ends without touching a cell must never have opened one. Ops
		# accumulate on the stroke and become one action at _commit_stroke.
		_stroke = {"layer": layer, "erase": erase, "undo": {}, "do_ops": [], "undo_ops": []}

	var canvas := get_viewport().get_canvas_transform()
	var local := TileBrush.viewport_to_local(layer, viewport_pos, canvas)
	var cells: Array[Vector2i]
	if ui.selected_block_is_full_tile():
		cells = TileBrush.paint_cells_for_local(layer, local, _map_tile_px())
	else:
		cells = TileBrush.block_cells(TileBrush.viewport_to_cell(layer, viewport_pos, canvas),
				ui.selected_block_cells())

	var source_id: int = -1 if erase else int(tile.get("source_id", -1))
	var atlas: Vector2i = Vector2i(-1, -1) if erase else tile.get("atlas_coords", Vector2i(-1, -1))
	var mirror_size := TileBrush.mirror_size_for(layer)
	# The twin write is OPT-IN per stroke (M5): read live from the "Mirror
	# paint" toggle so an author can turn the scaffold's symmetric mirroring
	# off and paint only where clicked. Default on preserves the M3 contract.
	var mirroring := ui.mirror_enabled()
	var recorded: Dictionary = _stroke.get("undo", {})
	for coords in cells:
		_paint_cell_in_stroke(layer, coords, recorded, erase, source_id, atlas)
		if mirroring:
			var mirrored := TileBrush.mirrored_cell(coords, cell_size, mirror_size)
			if mirrored != coords:
				_paint_cell_in_stroke(layer, mirrored, recorded, erase, source_id, atlas)


# Record the cell's pre-stroke state once, file its do/undo Callables into the
# stroke's op list, and apply it immediately so the canvas updates live. The
# action itself is created at _commit_stroke (the runtime UndoRedo has no
# cancel_action(), so an empty stroke must never have opened one). The undo
# methods must be real TileMapLayer methods — TileBrush.restore_cell_state is a
# static helper on a different object, which is an invalid Callable and made
# every undo error (the M3 bug).
func _paint_cell_in_stroke(layer: TileMapLayer, coords: Vector2i, recorded: Dictionary,
		erase: bool, source_id: int, atlas: Vector2i) -> void:
	var key := "%d:%d" % [coords.x, coords.y]
	if recorded.has(key):
		return  # already handled this stroke; keep its recorded pre-state
	var state: Dictionary = TileBrush.get_cell_state(layer, coords)
	recorded[key] = state
	var do_ops: Array = _stroke.get("do_ops", [])
	var undo_ops: Array = _stroke.get("undo_ops", [])
	if erase:
		do_ops.append(layer.erase_cell.bind(coords))
	else:
		do_ops.append(layer.set_cell.bind(coords, source_id, atlas, 0))
	if state.get("present", false):
		undo_ops.append(layer.set_cell.bind(coords, state.get("source_id", -1),
				state.get("atlas_coords", Vector2i(-1, -1)), state.get("alternative_tile", 0)))
	else:
		undo_ops.append(layer.erase_cell.bind(coords))
	if erase:
		layer.erase_cell(coords)
	else:
		layer.set_cell(coords, source_id, atlas, 0)


# Close ALL pending tool work — a right-press drag and a tile stroke — at the
# same lifecycle points: release, Escape, mode switch, map install, save,
# validate, play, exit, Undo/Redo. Safe to call when nothing is open.
func _commit_pending() -> void:
	_commit_drag()
	_commit_stroke()


# Close the active right-press drag as ONE undo action, created here at commit
# (never at grab — see _grab_move_target on why: the runtime UndoRedo cannot
# cancel an opened action, and a press without motion must leave no trace). A
# changed position commits; a position back at the original leaves no history
# entry. Undo during a drag first commits the drag at its current position.
func _commit_drag() -> void:
	if _drag.is_empty():
		return
	var node = _drag.get("node")
	var valid := false
	var final := Vector2.ZERO
	if node != null and is_instance_valid(node):
		valid = true
		if _drag.get("kind") == "lane":
			final = (node as Line2D).get_point_position(int(_drag.get("index", -1)))
		else:
			final = (node as Node2D).position
	var orig: Vector2 = _drag.get("orig", final)
	if valid and final != orig:
		var is_lane: bool = _drag.get("kind") == "lane"
		undo_redo.create_action("Move lane point" if is_lane else "Move building")
		if is_lane:
			var lane := node as Line2D
			var index := int(_drag.get("index", -1))
			undo_redo.add_do_method(lane.set_point_position.bind(index, final))
			undo_redo.add_undo_method(lane.set_point_position.bind(index, orig))
		else:
			var building := node as Node2D
			undo_redo.add_do_method(building.set_position.bind(final))
			undo_redo.add_undo_method(building.set_position.bind(orig))
		undo_redo.commit_action()
		ui.log_line("Moved %s: %s -> %s" % [
				_node_label(node, int(_drag.get("index", -1))), orig, final])
	if _drag.get("kind") == "lane" and mode != "lane":
		lane_overlay.lane = null  # the drag preview goes with the drag
		lane_overlay.queue_redraw()
	_drag = {}


# "lanes/mid[2]" / "buildings/blue/tower_2" — for the log and nothing else.
func _node_label(node: Node, point_index: int) -> String:
	var label := "%s/%s" % [node.get_parent().name, node.name]
	if point_index >= 0:
		label += "[%d]" % point_index
	return label


# Close the active tile stroke by turning its accumulated ops into ONE action.
# The action is created here — never at stroke open — because the runtime
# UndoRedo has no cancel_action(): a stroke that ends without touching a cell
# just clears, leaving no trace in history. Safe to call with no stroke open.
func _commit_stroke() -> void:
	if _stroke.is_empty():
		return
	var do_ops: Array = _stroke.get("do_ops", [])
	if not do_ops.is_empty():
		undo_redo.create_action("Erase tiles" if _stroke.get("erase") else "Paint tiles")
		for op in do_ops:
			undo_redo.add_do_method(op)
		for op in _stroke.get("undo_ops", []):
			undo_redo.add_undo_method(op)
		undo_redo.commit_action()
	_stroke = {}
