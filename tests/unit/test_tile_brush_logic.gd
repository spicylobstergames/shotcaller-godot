extends RefCounted

# =============================================================================
# Tile brush logic tests (tests/unit/test_tile_brush_logic.gd)
# =============================================================================
# Covers addons/map_editor/tile_brush_logic.gd — the editor-free core of tile
# painting: layer DISCOVERY (the map's own tiles/ground children plus the walls
# and trees contract layers), the reorder maths that makes a ground layer's
# draw order the author's to change, editor-camera click math, per-tile paint
# blocks, the mirror twin math (shared with the ported mirror_tiles.gd), the
# walls cell-size guard, TileSet tile listing, and paint/erase/state-restore
# primitives. The interactive stroke/undo layer is editor-only and untestable
# headless; the pick lists that read these helpers are driven by
# test_map_editor_tools.gd.
# =============================================================================

const TileBrush = preload("res://addons/map_editor/tile_brush_logic.gd")
const Scaffold = preload("res://addons/map_editor/map_scaffold.gd")


func run(harness) -> void:
	_test_layer_discovery(harness)
	_test_layer_reorder(harness)
	_test_ground_order_watch(harness)
	_test_move_refusal_note(harness)
	_test_mirrored_cell(harness)

	_test_mirror_size_for(harness)
	_test_click_math(harness)
	_test_paint_blocks(harness)
	_test_block_cells(harness)
	_test_block_options(harness)
	_test_tile_icon(harness)
	_test_walls_guard(harness)
	_test_list_layer_tiles(harness)
	_test_paint_erase_restore(harness)


# ---------------------------------------------------------------------------
# Layer discovery: the editors paint whatever the map actually has
# ---------------------------------------------------------------------------

func _test_layer_discovery(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var ground_n := Scaffold.GROUND_LAYERS.size()
	var layers: Array[Dictionary] = TileBrush.paintable_layers(map)

	harness.check_equal(layers.size(), ground_n + 2,
			"a scaffolded map offers one layer per ground texture, then walls, then trees")
	for i in ground_n:
		harness.check_equal(layers[i]["name"], Scaffold.GROUND_LAYERS[i],
				"ground layer %d is named the way the shipping maps name it" % i)
		harness.check_equal(layers[i]["kind"], "ground", "'%s' is kind ground" % Scaffold.GROUND_LAYERS[i])
		harness.check_equal(layers[i]["path"], "%s/%s" % [TileBrush.GROUND_CONTAINER, Scaffold.GROUND_LAYERS[i]],
				"'%s' is addressed through tiles/ground" % Scaffold.GROUND_LAYERS[i])
	harness.check_equal(layers[ground_n]["kind"], "walls", "walls follows every ground layer")
	harness.check_equal(layers[ground_n + 1]["kind"], "trees", "trees comes last")

	# The list IS the container's child order, because that order is what Godot
	# draws in: there is no second ordering anywhere to keep in sync.
	var children: Array = map.get_node(TileBrush.GROUND_CONTAINER).get_children()
	var follows_tree := true
	for i in ground_n:
		follows_tree = follows_tree and children[i] == map.get_node(layers[i]["path"])
	harness.check(follows_tree, "the ground half of the pick list is tiles/ground's own child order")

	harness.check_equal(TileBrush.layer_for_path(map, "tiles/ground/Mud"), map.get_node("tiles/ground/Mud"),
			"layer_for_path resolves a per-texture ground layer (name with no spaces)")
	harness.check_equal(TileBrush.layer_for_path(map, "tiles/ground/Brick Old"), map.get_node("tiles/ground/Brick Old"),
			"and one whose name contains a space")
	harness.check_equal(TileBrush.layer_for_path(map, "tiles/ground/nope"), null,
			"an unknown path resolves to null, so the editors log instead of painting nowhere")
	harness.check_equal(TileBrush.layer_for_path(null, "tiles/ground/Ground"), null,
			"a null map resolves to null")
	harness.check_equal(TileBrush.layer_index(map, layers[ground_n]["path"]), ground_n,
			"layer_index reports the pick-list position the editors grey their buttons from")
	harness.check_equal(TileBrush.layer_index(map, "tiles/ground/nope"), -1,
			"and -1 for a layer the map does not have")

	# A node that exists but is not a TileMapLayer must never reach a pick list
	# the tile tool would then refuse to paint into.
	var bare := Node2D.new()
	var tiles := Node2D.new()
	tiles.name = "tiles"
	var ground := Node2D.new()
	ground.name = "ground"
	tiles.add_child(ground)
	bare.add_child(tiles)
	harness.check_equal(TileBrush.paintable_layers(bare).size(), 0,
			"a tiles/ground full of non-TileMapLayer nodes offers no layers")
	harness.check_equal(TileBrush.layer_for_path(bare, "tiles/ground"), null,
			"a non-TileMapLayer under the contract path resolves to null")
	harness.check_equal(TileBrush.layer_for_path(map, TileBrush.GROUND_CONTAINER), null,
			"the container itself is never a paintable layer")

	var stray := Node2D.new()
	stray.name = "Decor"
	map.get_node(TileBrush.GROUND_CONTAINER).add_child(stray)
	harness.check_equal(TileBrush.paintable_layers(map).size(), ground_n + 2,
			"a stray non-TileMapLayer inside tiles/ground is not offered as a layer")
	harness.check_equal(TileBrush.layer_for_path(map, "tiles/ground/Decor"), null,
			"and cannot be painted")

	map.free()
	bare.free()


# ---------------------------------------------------------------------------
# Layer order: the tree order IS the draw order, and the author may change it
# ---------------------------------------------------------------------------

func _test_layer_reorder(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var expected := _expected_order()
	var ground_n := Scaffold.GROUND_LAYERS.size()
	harness.check_equal(_layer_names(map), expected, "a fresh scaffold draws in the shipping maps' order")

	# Refusals first. layer_move_target is what the editors grey their buttons
	# with, so it has to refuse exactly when move_layer refuses — a button that
	# looks live and does nothing is the bug this pins.
	harness.check_equal(TileBrush.layer_move_target(map, "tiles/ground/Ground", -1), -1,
			"the first ground layer has nowhere to move up")
	harness.check_equal(TileBrush.move_layer(map, "tiles/ground/Ground", -1), false,
			"and move_layer refuses at the top of the ground run")
	var water := "tiles/ground/Water"
	harness.check_equal(TileBrush.layer_move_target(map, water, 1), -1,
			"the last ground layer has nowhere to move down")
	harness.check_equal(TileBrush.move_layer(map, water, 1), false,
			"and move_layer refuses at the bottom of the ground run")
	for contract in [TileBrush.CONTRACT_LAYERS["walls"], TileBrush.CONTRACT_LAYERS["trees"]]:
		harness.check_equal(TileBrush.layer_move_target(map, contract, -1), -1,
				"'%s' is a contract layer: gameplay reads it by name, so its order is fixed" % contract)
		harness.check_equal(TileBrush.move_layer(map, contract, 1), false,
				"and move_layer refuses it in both directions")
	harness.check_equal(TileBrush.move_layer(map, "tiles/ground/nope", -1), false,
			"a path the map does not have cannot move")

	# A real move: Water steps up past Brick Square, and the pick list follows,
	# because the list reads the tree and the tree is what Godot draws in.
	var target := TileBrush.layer_move_target(map, water, -1)
	var original: int = map.get_node(water).get_index()
	harness.check(target >= 0, "Water can move up one paintable slot")
	harness.check(TileBrush.move_layer(map, water, -1), "move_layer performs it")
	var moved := _layer_names(map)
	harness.check_equal(moved[ground_n - 2], "Water", "Water now draws one slot earlier")
	harness.check_equal(moved[ground_n - 1], "Brick Square", "and Brick Square took Water's old slot")

	# The undo recipe both editors commit — move_child back to the index the
	# layer had BEFORE the move — restores the container exactly.
	var container: Node = map.get_node(TileBrush.GROUND_CONTAINER)
	container.move_child(map.get_node(water), original)
	harness.check_equal(_layer_names(map), expected, "undoing with the captured original index is exact")

	# Down then up is the identity, which is what Undo then Redo of a move needs.
	harness.check(TileBrush.move_layer(map, "tiles/ground/Ground", 1), "Ground can move down")
	harness.check(TileBrush.move_layer(map, "tiles/ground/Ground", -1), "and back up")
	harness.check_equal(_layer_names(map), expected, "a move and its reverse leave the order untouched")

	# A stray non-TileMapLayer between two ground layers must not skew the maths:
	# the destination is the NEIGHBOURING PAINTABLE layer's index, not the
	# layer's own index +/- 1, so a move is one slot in the order an author sees.
	var stray := Node2D.new()
	stray.name = "Decor"
	container.add_child(stray)
	container.move_child(stray, 5)  # … Brick Old, Decor, Brick …
	var brick_old := "tiles/ground/Brick Old"
	var own_index: int = map.get_node(brick_old).get_index()
	harness.check_equal(own_index, 4, "Brick Old sits at child index 4 with Decor parked after it")
	var down_target := TileBrush.layer_move_target(map, brick_old, 1)
	harness.check_equal(down_target, 6, "its target is Brick's index (6), not own index + 1")
	harness.check(TileBrush.move_layer(map, brick_old, 1), "and the layer still moves one paintable slot")
	harness.check_equal(_layer_names(map).slice(4, 7), ["Brick", "Brick Old", "Brick Square"],
			"the paintable order swapped by exactly one slot around the stray node")
	container.move_child(map.get_node(brick_old), own_index)
	harness.check_equal(_layer_names(map), expected, "the same undo recipe works with a stray node present")

	map.free()


# ---------------------------------------------------------------------------
# The refusal note both editors log beside the greyed Move buttons
# ---------------------------------------------------------------------------

# Greyed buttons are silent: a disabled Godot Button never emits `pressed` from a
# click, so the log has to carry the reason. It is computed from the PICK LIST (the
# same snapshot the greying uses) rather than from a second tree walk, so the note
# and the buttons cannot disagree — which is also why these assertions can feed the
# function hand-built lists.
func _test_move_refusal_note(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var layers: Array[Dictionary] = TileBrush.paintable_layers(map)
	var ground_n := Scaffold.GROUND_LAYERS.size()

	var first_note := TileBrush.move_refusal_note(layers, "tiles/ground/Ground")
	harness.check(first_note.contains("Move up disabled"),
			"the first ground layer is explained as an end-of-run refusal")
	harness.check(first_note.contains("Move down works"),
			"and the note says which direction is still open, not that the layer is stuck")
	var last_note := TileBrush.move_refusal_note(layers, "tiles/ground/Water")
	harness.check(last_note.contains("Move down disabled"),
			"the last ground layer is explained the other way round")
	harness.check_equal(TileBrush.move_refusal_note(layers, "tiles/ground/Grass"), "",
			"a layer in the middle of the ground run has nothing to apologise for")

	for contract in [TileBrush.CONTRACT_LAYERS["walls"], TileBrush.CONTRACT_LAYERS["trees"]]:
		var note := TileBrush.move_refusal_note(layers, contract)
		harness.check(note.contains("contract layer"),
				"'%s' is explained by the contract, not by an index" % contract)
		harness.check(note.contains("by name"),
				"and the note names the reason gameplay cannot let it move")

	harness.check_equal(TileBrush.move_refusal_note(layers, ""), "",
			"nothing selected has no reason to report (the host's own refusal covers it)")
	harness.check(TileBrush.move_refusal_note(layers, "tiles/ground/Gone").contains("not a layer"),
			"a path the map no longer has is reported as such")
	harness.check_equal(TileBrush.move_refusal_note([], "tiles/ground/Ground"), "",
			"an empty pick list reports nothing — there is no selection to explain")

	# A hand-made map with ONE ground layer: the ends are not a pair to explain,
	# the layer has nothing on either side.
	var solo: Array[Dictionary] = [{"path": "tiles/ground/Ground", "name": "Ground", "kind": "ground"}]
	harness.check(TileBrush.move_refusal_note(solo, "tiles/ground/Ground").contains("only ground layer"),
			"a lone ground layer is refused with the honest reason")
	# kind, not the name, decides: a ground layer someone CALLED Walls is still a
	# ground layer (paintable_layers derives kind from the tree), and a ground entry
	# under a walls-looking path is still not a contract layer.
	var named_walls: Array[Dictionary] = [
		{"path": "tiles/ground/Ground", "name": "Ground", "kind": "ground"},
		{"path": "tiles/ground/Walls", "name": "Walls", "kind": "ground"},
		{"path": "tiles/ground/Grass", "name": "Grass", "kind": "ground"},
	]
	harness.check_equal(TileBrush.move_refusal_note(named_walls, "tiles/ground/Walls"), "",
			"a ground layer named Walls is movable: kind comes from the tree, not the name")
	harness.check(TileBrush.move_refusal_note(named_walls, "tiles/ground/Grass").contains("last tiles/ground layer"),
			"and it is the layer at the end of the run that gets refused")

	map.free()


# ---------------------------------------------------------------------------
# The engine hook the Godot dock follows the tree with (pinned here because the
# dock is editor-only and is never instantiated headless)
# ---------------------------------------------------------------------------

# editor_dock.gd re-reads tiles/ground when the tree changes underneath it — an
# editor-side Ctrl+Z / Ctrl+Y of a Move, or a hand reorder in the Scene tree dock —
# by watching the container's child_order_changed. That only works if 4.7.2 exposes
# it as a SIGNAL (the same name is also a virtual method, and a virtual method
# alone would need a custom Node class the map does not have) and if it fires on
# move_child, not only on add/remove. If this quietly stops being true, the dock's
# dropdown starts showing an order the map will not draw in while painting still
# works — precisely the half-failure a suite should catch.
func _test_ground_order_watch(harness) -> void:
	var root := Node.new()
	var container := Node.new()
	container.name = "ground"
	root.add_child(container)
	harness.check(container.has_signal("child_order_changed"),
			"child_order_changed is a SIGNAL on 4.7.2, so a dock can watch a map's container without subclassing it")
	harness.check(not container.has_signal("tree_order_changed"),
			"there is no tree_order_changed signal to watch instead (the name that sounds obvious does not exist)")
	harness.check(not container.has_method("get_index_in_parent"),
			"and the reorder maths has to use get_index(): get_index_in_parent() is not a method here")

	var fires: Array[String] = []
	container.child_order_changed.connect(func() -> void:
		var names: Array[String] = []
		for child in container.get_children():
			names.append(String(child.name))
		fires.append(", ".join(names)))
	for layer_name in ["A", "B", "C"]:
		var child := Node.new()
		child.name = layer_name
		container.add_child(child)
	harness.check_equal(fires.size(), 3, "each add_child reports itself to the watcher")
	harness.check_equal(fires[-1], "A, B, C", "and a rebuild done inside the watcher sees the current children")

	# The exact pair the production editors commit: do = move to the neighbour's
	# index, undo = move back to the index captured before the move. Both halves
	# have to reach the watcher, because Ctrl+Z and Ctrl+Y are editor-side.
	var moved: Node = container.get_child(2)
	var original: int = moved.get_index()
	fires.clear()
	container.move_child(moved, 1)
	harness.check_equal(fires.size(), 1, "move_child reports the reorder (this is what a Move does)")
	harness.check_equal(fires[-1], "A, C, B", "the watcher sees the NEW order, so the pick list shows it")
	fires.clear()
	container.move_child(moved, original)
	harness.check_equal(fires.size(), 1, "the undo half reports too — Ctrl+Z is not invisible to the dock")
	harness.check_equal(fires[-1], "A, B, C", "and it lands back on the original order")

	fires.clear()
	container.remove_child(moved)
	harness.check_equal(fires.size(), 1, "a layer leaving the container reports too, so no dead entry stays listed")

	root.free()


# The pick list's names, which is the map's draw order read back out.
func _layer_names(map: Node) -> Array[String]:
	var names: Array[String] = []
	for entry in TileBrush.paintable_layers(map):
		names.append(entry["name"])
	return names


func _expected_order() -> Array[String]:
	var names: Array[String] = []
	for layer_name in Scaffold.GROUND_LAYERS:
		names.append(layer_name)
	names.append("Walls")
	names.append("Trees")
	return names



# ---------------------------------------------------------------------------
# Mirror twin math (shared with the ported mirror_tiles.gd)
# ---------------------------------------------------------------------------

func _test_mirrored_cell(harness) -> void:
	# Established values from the old TileMap-based mirror_tiles.gd, kept
	# verbatim by the port: 32px cells on a 100x80 map.
	var cell_size := Vector2i(32, 32)
	var area := Vector2(100 * 32, 80 * 32)
	harness.check_equal(TileBrush.mirrored_cell(Vector2i(0, 0), cell_size, area), Vector2i(98, 78),
			"mirror(0,0) is (98,78) on a 100x80 map (established formula)")
	harness.check_equal(TileBrush.mirrored_cell(Vector2i(98, 78), cell_size, area), Vector2i(0, 0),
			"mirror(98,78) is (0,0) — the pair closes")

	# Involution + reversibility on a seeded sample and a full small sweep.
	var rng := RandomNumberGenerator.new()
	rng.seed = 20240101
	var failures := 0
	for i in 100:
		var a := Vector2i(rng.randi_range(0, 99), rng.randi_range(0, 79))
		if TileBrush.mirrored_cell(TileBrush.mirrored_cell(a, cell_size, area), cell_size, area) != a:
			failures += 1
	harness.check_equal(failures, 0,
			"involution holds for 100 seeded samples on a 100x80 map")

	var small := Vector2(50 * 32, 50 * 32)
	failures = 0
	for x in 50:
		for y in 50:
			var a := Vector2i(x, y)
			var b := TileBrush.mirrored_cell(a, cell_size, small)
			if TileBrush.mirrored_cell(b, cell_size, small) != a:
				failures += 1
	harness.check_equal(failures, 0,
			"reversibility holds for all 2500 cells of a 50x50 map")

	# Odd sizes keep the established (7,7) <-> (6,6) pairing.
	var odd := Vector2(15 * 64, 15 * 64)
	harness.check_equal(TileBrush.mirrored_cell(Vector2i(7, 7), Vector2i(64, 64), odd), Vector2i(6, 6),
			"odd map: (7,7) mirrors to (6,6)")

	# No mirror area / no cell size -> unchanged (callers skip the twin).
	harness.check_equal(TileBrush.mirrored_cell(Vector2i(3, 4), cell_size, Vector2.ZERO), Vector2i(3, 4),
			"a ZERO mirror area disables mirroring")
	harness.check_equal(TileBrush.mirrored_cell(Vector2i(3, 4), Vector2i.ZERO, area), Vector2i(3, 4),
			"a ZERO cell size disables mirroring")


# ---------------------------------------------------------------------------
# Mirror area resolution: layer export wins, then the owning BaseMap
# ---------------------------------------------------------------------------

func _test_mirror_size_for(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var walls: TileMapLayer = map.get_node("tiles/walls/Walls")

	# Plain TileMapLayer has no map_size property; with no owner there is
	# nothing to fall back to.
	harness.check_equal(TileBrush.mirror_size_for(walls), Vector2.ZERO,
			"no export and no owner -> no mirror area")

	# Owner fallback: the scaffolded map's size.
	walls.owner = map
	harness.check_equal(TileBrush.mirror_size_for(walls), map.size,
			"the owning BaseMap's size is the mirror area fallback")

	# The ported script's map_size export wins over the owner.
	var ported: TileMapLayer = (load("res://map/tool/mirror_tiles.gd") as GDScript).new()
	ported.map_size = Vector2(640, 640)
	ported.owner = map
	harness.check_equal(TileBrush.mirror_size_for(ported), Vector2(640, 640),
			"the layer's map_size export wins over the owner")

	map.free()
	ported.free()


# ---------------------------------------------------------------------------
# Click math: editor camera + layer transform -> cells
# ---------------------------------------------------------------------------

func _test_click_math(harness) -> void:
	# The 2D editor camera exactly as CanvasItemEditor builds it (see
	# test_lane_logic.gd): world (0,0) at viewport (1024,512), 0.5x zoom.
	var camera := Transform2D(Vector2(0.5, 0.0), Vector2(0.0, 0.5), Vector2(1024, 512))
	var layer := _layer_with_tileset(64)
	layer.position = Vector2(256, 128)

	var click_on_origin := camera * Vector2(256, 128)
	harness.check_equal(TileBrush.viewport_to_cell(layer, click_on_origin, camera), Vector2i(0, 0),
			"a click on the layer origin is cell (0,0) under a panned/zoomed camera")

	var click_next_cell := camera * (Vector2(256, 128) + Vector2(96, 0))
	harness.check_equal(TileBrush.viewport_to_cell(layer, click_next_cell, camera), Vector2i(1, 0),
			"a click 96px into the layer is cell (1,0) (floored onto the 64px grid)")

	# 8px ground cells: the same click math floors at 8px.
	var ground := _layer_with_tileset(8)
	ground.position = Vector2(256, 128)
	var ground_click := camera * (Vector2(256, 128) + Vector2(4, 4))
	harness.check_equal(TileBrush.viewport_to_cell(ground, ground_click, camera), Vector2i(0, 0),
			"8px cells floor independently: a click 4px into the layer is cell (0,0)")

	layer.free()
	ground.free()


# ---------------------------------------------------------------------------
# Paint blocks: one click covers a whole map tile of layer cells
# ---------------------------------------------------------------------------

func _test_paint_blocks(harness) -> void:
	var walls := _layer_with_tileset(64)
	harness.check_equal(TileBrush.paint_cells_for_local(walls, Vector2(70, 10), 64).size(), 1,
			"a 64px-cell layer paints exactly one cell per map tile")
	harness.check_equal(TileBrush.paint_cells_for_local(walls, Vector2(70, 10), 64), [Vector2i(1, 0)] as Array[Vector2i],
			"a click at local (70,10) paints cell (1,0)")

	var ground := _layer_with_tileset(8)
	var block := TileBrush.paint_cells_for_local(ground, Vector2(70, 10), 64)
	harness.check_equal(block.size(), 64,
			"an 8px-cell layer paints an 8x8 block per map tile")
	var xs := {}
	var ys := {}
	for cell in block:
		xs[cell.x] = true
		ys[cell.y] = true
	harness.check_equal(xs.keys().min(), 8,
			"the 8px block starts at cell x=8 for local x=70")
	harness.check_equal(xs.keys().max(), 15,
			"the 8px block ends at cell x=15 (covering the whole 64px tile)")

	var trees := _layer_with_tileset(24)
	var tree_block := TileBrush.paint_cells_for_local(trees, Vector2(10, 10), 64)
	harness.check_equal(tree_block.size(), 9,
			"a 24px-cell layer paints a 3x3 block per map tile")

	walls.free()
	ground.free()
	trees.free()


# ---------------------------------------------------------------------------
# Detail blocks: n x n cells anchored at the clicked cell
# ---------------------------------------------------------------------------

func _test_block_cells(harness) -> void:
	var block := TileBrush.block_cells(Vector2i(5, 7), 1)
	harness.check_equal(block, [Vector2i(5, 7)] as Array[Vector2i],
			"a 1-cell block is just the clicked cell")

	var pair := TileBrush.block_cells(Vector2i(5, 7), 2)
	harness.check_equal(pair.size(), 4,
			"a 2-cell block covers 4 cells")
	harness.check(Vector2i(6, 8) in pair,
			"the block extends down-right from the clicked cell")

	harness.check_equal(TileBrush.block_cells(Vector2i(3, 3), 0).size(), 1,
			"a non-positive block size clamps to a single cell")


func _test_block_options(harness) -> void:
	harness.check_equal(TileBrush.block_options_for(Vector2i(8, 8), 64), [1, 2, 4, 8] as Array[int],
			"8px ground cells offer 1/2/4/8-cell blocks (8 = full tile)")
	harness.check_equal(TileBrush.block_options_for(Vector2i(24, 24), 64), [1, 2, 3] as Array[int],
			"24px tree cells offer 1/2/3-cell blocks (3 = full tile)")
	harness.check_equal(TileBrush.block_options_for(Vector2i(64, 64), 64), [1] as Array[int],
			"64px walls offer only the single cell")
	harness.check_equal(TileBrush.block_options_for(Vector2i.ZERO, 64), [1] as Array[int],
			"a missing cell size offers only the single cell")


# ---------------------------------------------------------------------------
# Tile preview icons for the dock picker
# ---------------------------------------------------------------------------

func _test_tile_icon(harness) -> void:
	# A real CPU-side image: GradientTexture2D.get_image() is null under the
	# headless dummy renderer, but ImageTexture keeps its source image.
	# 64px so the icon path exercises the downscale.
	var ts := TileSet.new()
	ts.tile_size = Vector2i(64, 64)
	var source := TileSetAtlasSource.new()
	var image := Image.create_empty(64, 64, false, Image.FORMAT_RGBA8)
	image.fill_rect(Rect2i(0, 0, 64, 64), Color.RED)
	var texture := ImageTexture.create_from_image(image)
	source.texture = texture
	source.texture_region_size = Vector2i(64, 64)
	source.create_tile(Vector2i(0, 0))
	ts.add_source(source, 0)

	var icon := TileBrush.tile_icon(ts, 0, Vector2i(0, 0))
	harness.check(icon != null,
			"a readable tile yields a preview icon")
	if icon != null:
		harness.check(icon.get_width() == 96 and icon.get_height() == 96,
				"a 64px tile is upscaled 4x to a 96x96 icon (nearest-neighbor)")

	# An 8px ground cell must upscale too — it was invisible at native size.
	var ts_tiny := TileSet.new()
	ts_tiny.tile_size = Vector2i(8, 8)
	var tiny_source := TileSetAtlasSource.new()
	var tiny_image := Image.create_empty(8, 8, false, Image.FORMAT_RGBA8)
	tiny_image.fill_rect(Rect2i(0, 0, 8, 8), Color.BLUE)
	tiny_source.texture = ImageTexture.create_from_image(tiny_image)
	tiny_source.texture_region_size = Vector2i(8, 8)
	tiny_source.create_tile(Vector2i(0, 0))
	ts_tiny.add_source(tiny_source, 0)
	var tiny_icon := TileBrush.tile_icon(ts_tiny, 0, Vector2i(0, 0))
	harness.check(tiny_icon != null and tiny_icon.get_width() == 96,
			"an 8px ground cell upscales to the 96px icon box")

	harness.check_equal(TileBrush.tile_icon(ts, 5, Vector2i(0, 0)), null,
			"a missing source yields no icon")
	harness.check_equal(TileBrush.tile_icon(ts, 0, Vector2i(9, 9)), null,
			"a missing atlas tile yields no icon")
	harness.check_equal(TileBrush.tile_icon(null, 0, Vector2i(0, 0)), null,
			"a null TileSet yields no icon")


# ---------------------------------------------------------------------------
# Walls guard: navigation grids walls cells by tile_size
# ---------------------------------------------------------------------------

func _test_walls_guard(harness) -> void:
	var map: Node = Scaffold.new().build_map()

	var walls: TileMapLayer = map.get_node("tiles/walls/Walls")
	harness.check_equal(TileBrush.walls_guard_message(map, "walls", walls), "",
			"the scaffold's walls TileSet (64px) passes the guard")
	harness.check_equal(TileBrush.walls_guard_message(map, "ground", map.get_node("tiles/ground/Ground")), "",
			"non-walls brushes are never guarded (ground legitimately runs 8px cells)")

	var map_child := Node2D.new()
	map_child.name = "tiles"
	var fake_walls := Node2D.new()
	fake_walls.name = "walls"
	map_child.add_child(fake_walls)
	harness.check_equal(TileBrush.walls_guard_message(map_child, "walls", null), "",
			"a null layer is not guarded here (resolution reports it separately)")

	# A walls TileSet with the wrong cell size must be refused with a message:
	# swap the scaffold map's walls TileSet (BaseMap.tile_size = 64) for a
	# 32px one.
	var walls_tile_set: TileSet = walls.tile_set
	walls.tile_set = _tileset_with_tiles(32, 1)
	harness.check(TileBrush.walls_guard_message(map, "walls", walls) != "",
			"a walls TileSet whose cell size differs from tile_size is refused")
	# The guard is about the LAYER navigation.gd grids, not about a cached word:
	# a pick list that has not caught up with the tree yet (or a caller that could
	# not resolve the kind) must still not let an unguarded stroke into walls.
	harness.check(TileBrush.walls_guard_message(map, "ground", walls) != "",
			"a stale 'ground' kind still cannot smuggle a stroke past the walls guard")
	harness.check(TileBrush.walls_guard_message(map, "", walls) != "",
			"and neither can an unresolved kind")
	harness.check_equal(TileBrush.walls_guard_message(map, "ground", map.get_node("tiles/ground/Ground")), "",
			"while the real ground layers stay unguarded against a broken walls TileSet")
	walls.tile_set = walls_tile_set

	map.free()


# ---------------------------------------------------------------------------
# Tile listing: (source, atlas) pairs for the dock picker
# ---------------------------------------------------------------------------

func _test_list_layer_tiles(harness) -> void:
	var layer := _layer_with_tileset(64)  # source 0 with one tile at (0,0)
	var tiles := TileBrush.list_layer_tiles(layer)
	harness.check_equal(tiles.size(), 1,
			"a one-tile TileSet lists one (source, atlas) pair")
	harness.check_equal(tiles[0], {"source_id": 0, "atlas_coords": Vector2i(0, 0)},
			"the listed pair carries the source id and atlas coords")

	# A second source with its own tile extends the list — walls sources ARE
	# teams (0 = blue, else red), so the picker must offer sources.
	var second := TileSetAtlasSource.new()
	var texture := PlaceholderTexture2D.new()
	texture.size = Vector2i(64, 64)
	second.texture = texture
	second.create_tile(Vector2i(0, 0))
	second.create_tile(Vector2i(1, 0))
	layer.tile_set.add_source(second, 1)
	tiles = TileBrush.list_layer_tiles(layer)
	harness.check_equal(tiles.size(), 3,
			"tiles from every source are listed")
	harness.check(tiles.any(func(t): return t.source_id == 1 and t.atlas_coords == Vector2i(1, 0)),
			"the second source's (1,0) tile is listed with its source id")

	var bare := TileMapLayer.new()
	harness.check_equal(TileBrush.list_layer_tiles(bare).size(), 0,
			"a layer without a TileSet lists nothing")

	layer.free()
	bare.free()


# ---------------------------------------------------------------------------
# Paint/erase/state-restore primitives with mirrored twins
# ---------------------------------------------------------------------------

func _test_paint_erase_restore(harness) -> void:
	# The ported mirror-script layer carries the map_size export the mirror
	# area resolves from (a plain TileMapLayer has no such property).
	var layer: TileMapLayer = (load("res://map/tool/mirror_tiles.gd") as GDScript).new()
	layer.tile_set = _tileset_with_tiles(64, 1)
	layer.map_size = Vector2(256, 256)  # 4x4 tiles: (0,0) <-> (2,2)

	TileBrush.paint_cells(layer, [Vector2i(0, 0)] as Array[Vector2i], 0, Vector2i(0, 0), 0)
	harness.check(layer.get_cell_source_id(Vector2i(0, 0)) == 0,
			"paint_cells paints the requested cell")
	harness.check(layer.get_cell_source_id(Vector2i(2, 2)) == 0,
			"paint_cells paints the mirrored twin (0,0 -> 2,2 on a 4x4 map)")

	TileBrush.erase_cells(layer, [Vector2i(0, 0)] as Array[Vector2i])
	harness.check(layer.get_cell_source_id(Vector2i(0, 0)) == -1,
			"erase_cells clears the requested cell")
	harness.check(layer.get_cell_source_id(Vector2i(2, 2)) == -1,
			"erase_cells clears the mirrored twin too")

	# State capture/restore is what stroke undo replays.
	TileBrush.paint_cells(layer, [Vector2i(1, 1)] as Array[Vector2i], 1, Vector2i(0, 0), 0)
	var state := TileBrush.get_cell_state(layer, Vector2i(1, 1))
	TileBrush.paint_cells(layer, [Vector2i(1, 1)] as Array[Vector2i], 0, Vector2i(0, 0), 0)
	harness.check(layer.get_cell_source_id(Vector2i(1, 1)) == 0,
			"a repaint over an existing cell takes the new source")
	TileBrush.restore_cell_state(layer, Vector2i(1, 1), state)
	harness.check(layer.get_cell_source_id(Vector2i(1, 1)) == 1,
			"restore_cell_state puts back the previous source (undo replay)")

	var empty_state := TileBrush.get_cell_state(layer, Vector2i(3, 3))
	TileBrush.paint_cells(layer, [Vector2i(3, 3)] as Array[Vector2i], 0, Vector2i(0, 0), 0)
	TileBrush.restore_cell_state(layer, Vector2i(3, 3), empty_state)
	harness.check(layer.get_cell_source_id(Vector2i(3, 3)) == -1,
			"restoring a captured empty state erases the cell again")

	layer.free()


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# A TileMapLayer whose TileSet has source 0 with `tile_count` tiles at (0,0),
# (1,0), ...
func _layer_with_tileset(cell_px: int, tile_count: int = 1) -> TileMapLayer:
	var layer := TileMapLayer.new()
	layer.tile_set = _tileset_with_tiles(cell_px, tile_count)
	return layer


func _tileset_with_tiles(cell_px: int, tile_count: int) -> TileSet:
	var ts := TileSet.new()
	ts.tile_size = Vector2i(cell_px, cell_px)
	var source := TileSetAtlasSource.new()
	var texture := PlaceholderTexture2D.new()
	texture.size = Vector2i(cell_px, cell_px)
	source.texture = texture
	# The region size defaults to 16x16; real atlas sources declare their own,
	# and the icon math reads it — so tests must declare it too.
	source.texture_region_size = Vector2i(cell_px, cell_px)
	for i in tile_count:
		source.create_tile(Vector2i(i, 0))
	ts.add_source(source, 0)
	return ts
