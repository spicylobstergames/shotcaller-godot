extends RefCounted

# =============================================================================
# Map forge tests (tests/unit/test_map_forge.gd)
# =============================================================================
# Covers tools/map_forge/: the generator that writes the left-to-right maps
# (map/maps/left_right_one_lane_map.tscn, left_right_three_lane_map.tscn) by
# subclassing the editor scaffold (addons/map_editor/map_scaffold.gd).
#
# What must not drift, in order of how much it would hurt:
#   1. The shipped maps satisfy the runtime contract and their lanes are WALKABLE
#      end to end at the gameplay resolution (64px cells), because navigation.gd
#      turns every Walls cell into a block and a building blocks its own cell.
#   2. Symmetry is real, not aspirational: painted coverage is closed under
#      TileBrush.mirrored_cell (the mirror the editors' mirror-paint tool uses),
#      and Walls is closed under span rotation WITH its team bit flipped, because
#      a wall is both a level span and an ownership marker.
#   3. Every authored thing lives on the blue side. Red is never authored, so red
#      cannot diverge.
#   4. Forging is deterministic (same spec -> same cell signature), otherwise the
#      maps in the repo are not the maps the generator produces.
#   5. The learned tile grammar actually covers the painting: a cell that falls
#      through to tier "none" is a hole in the map.
#
# The in-suite forges write to user://maps/ and clean up; the shipped maps in
# res://map/maps/ are asserted as committed files, not regenerated.
# =============================================================================

const MapForge := preload("res://tools/map_forge/map_forge.gd")
const LevelLayout := preload("res://tools/map_forge/level_layout.gd")
const TileRules := preload("res://tools/map_forge/tile_rules.gd")
const TileBrush := preload("res://addons/map_editor/tile_brush_logic.gd")
const Validator := preload("res://addons/map_editor/map_validator.gd")

const OneLaneForge = preload("res://map/maps/left_right_one_lane_map.tscn")
const ThreeLaneForge = preload("res://map/maps/left_right_three_lane_map.tscn")

const SWAP_LANES := {"top": "bot", "bot": "top", "mid": "mid"}
const TEAM_STRUCTURE_NAMES: PackedStringArray = ["castle", "barrack", "tower"]
# A church is friendly furniture, not a neutral: PrayerAction/OrderAction match it by
# display_name and it lives in a team directory, so it is deliberately absent from
# map.neutrals (which lists the camps conquest and lumber-hiring rules look for).
const FRIENDLY_STRUCTURE_NAMES: PackedStringArray = ["church"]
const BLUE_HALF_TOLERANCE := 1.0


func run(harness) -> void:
	var rules: Dictionary = TileRules.learn()
	_test_shipped_maps_validate(harness)
	_test_shipped_maps_are_walkable(harness)
	_test_shipped_maps_are_symmetric(harness)
	_test_layout_specs_are_left_to_right(harness)
	_test_layout_authors_only_one_side(harness)
	_test_layout_geometry_helpers(harness)
	_test_tile_grammar_covers_the_paint_layers(harness, rules)
	_test_forged_map_is_symmetric_and_clean(harness, rules)
	_test_forging_is_deterministic(harness, rules)
	_test_new_game_menu_offers_the_left_right_maps(harness)


# ---------------------------------------------------------------------------
# The maps committed to the repo are contract-clean
# ---------------------------------------------------------------------------

func _test_shipped_maps_validate(harness) -> void:
	for entry in [["left_right_one_lane_map", OneLaneForge, 1], ["left_right_three_lane_map", ThreeLaneForge, 3]]:
		var map: Node = (entry[1] as PackedScene).instantiate()
		var problems: Array = Validator.new().validate(map)
		var errors := _errors(problems)
		harness.check_equal(errors.size(), 0, "%s validates with zero errors%s" % [entry[0], _describe(errors)])
		var lanes: Node = map.get_node_or_null("lanes")
		harness.check_equal(lanes.get_child_count() if lanes else 0, int(entry[2]),
				"%s has %d lane(s)" % [entry[0], int(entry[2])])
		for team in ["blue", "red"]:
			var team_node: Node = map.get_node_or_null("buildings/%s" % team)
			harness.check(team_node != null and team_node.get_child_count() >= 4,
					"%s has a %s side with buildings" % [entry[0], team])
		for layer_name in ["tiles/ground/Ground", "tiles/ground/Grass", "tiles/walls/Walls", "tiles/trees/Trees"]:
			var layer: TileMapLayer = map.get_node_or_null(layer_name) as TileMapLayer
			harness.check(layer != null and layer.get_used_cells().size() > 0,
					"%s paints %s" % [entry[0], layer_name])
		map.free()


# ---------------------------------------------------------------------------
# Walkable at the resolution the game actually navigates at: every lane's own
# spawn cell must reach the enemy spawn cell through 64px cells that are neither
# a painted Walls cell nor a building's cell, and the corridor must not pinch to
# a single cell anywhere along it.
# ---------------------------------------------------------------------------

func _test_shipped_maps_are_walkable(harness) -> void:
	for entry in [["left_right_one_lane_map", OneLaneForge], ["left_right_three_lane_map", ThreeLaneForge]]:
		var map: Node = (entry[1] as PackedScene).instantiate()
		var blocked := _blocked_cells(map)
		var size: Vector2 = (map as BaseMap).size
		var grid := LevelLayout.grid_cells(size, LevelLayout.TILE)
		var lanes: Node = map.get_node_or_null("lanes")
		if lanes == null:
			harness.check(false, "%s has a lanes node" % entry[0])
			map.free()
			continue
		for lane in lanes.get_children():
			var line := lane as Line2D
			if line == null or line.points.size() < 2:
				continue
			var from_cell := Vector2i((line.points[0] / float(LevelLayout.TILE)).floor())
			var to_cell := Vector2i((line.points[line.points.size() - 1] / float(LevelLayout.TILE)).floor())
			harness.check(not blocked.has(from_cell), "%s lane '%s' spawn cell is not blocked" % [entry[0], lane.name])
			harness.check(_reaches(from_cell, to_cell, blocked, grid),
					"%s lane '%s' walks from its own gate to the enemy gate" % [entry[0], lane.name])
			harness.check(_narrowest_free(line, blocked, grid) >= 2,
					"%s lane '%s' is at least two 64px cells wide all the way along" % [entry[0], lane.name])
		map.free()


# ---------------------------------------------------------------------------
# Fairness, measured the way the MOBA references say to measure it: rotate the
# map 180 degrees and compare. Buildings are compared by rotation position with
# the lane names swapped (top<->bot), walls by span rotation with the team bit
# flipped, painted decoration by the editors' own cell mirror.
# ---------------------------------------------------------------------------

func _test_shipped_maps_are_symmetric(harness) -> void:
	for entry in [["left_right_one_lane_map", OneLaneForge], ["left_right_three_lane_map", ThreeLaneForge]]:
		var map: Node = (entry[1] as PackedScene).instantiate()
		var size: Vector2 = (map as BaseMap).size
		var grid := LevelLayout.grid_cells(size, LevelLayout.TILE)

		var inventory := _inventory(map, size)
		harness.check_equal(int(inventory["missing"]), 0, "%s: every blue building has its rotation twin on red (%s)" % [
				entry[0], str(inventory["detail"])])
		harness.check_equal(int(inventory["red_only"]), 0, "%s: red has no building blue lacks" % entry[0])

		var walls: TileMapLayer = map.get_node_or_null("tiles/walls/Walls") as TileMapLayer
		var wall_missing := 0
		var wall_team := 0
		var blue_walls := 0
		for cell in walls.get_used_cells():
			var here: Vector2i = cell as Vector2i
			var twin_source := walls.get_cell_source_id(LevelLayout.rotate_cell(here, grid))
			if twin_source < 0:
				wall_missing += 1
			elif twin_source != 1 - walls.get_cell_source_id(here):
				wall_team += 1
			if walls.get_cell_source_id(here) == 0:
				blue_walls += 1
		harness.check(wall_missing == 0, "%s: every wall span has its mirrored span (%d missing)" % [entry[0], wall_missing])
		harness.check(wall_team == 0, "%s: a blue wall mirrors to a red wall (%d wrong)" % [entry[0], wall_team])
		harness.check(blue_walls * 2 == walls.get_used_cells().size(), "%s: walls split evenly between the teams" % entry[0])

		var unmirrored := _unmirrored_cells(map, size)
		harness.check(unmirrored == 0, "%s: painted coverage is closed under TileBrush.mirrored_cell (%d cells)" % [
				entry[0], unmirrored])
		map.free()


# ---------------------------------------------------------------------------
# The layout data, without building anything
# ---------------------------------------------------------------------------

func _test_layout_specs_are_left_to_right(harness) -> void:
	var specs: Array = LevelLayout.specs()
	harness.check_equal(specs.size(), 2, "the layout offers the one-lane and three-lane left-to-right maps")
	for entry in specs:
		var spec: Dictionary = entry
		var name := str(spec["name"])
		var size: Vector2 = spec["size"] as Vector2
		var limit: Vector2 = spec["camera_limit"] as Vector2
		var zoom: Vector2 = spec["zoom_limit"] as Vector2
		harness.check(name.begins_with("left_right_"), "%s is named as a left-to-right map" % name)
		harness.check(size.x > size.y, "%s is wider than it is tall (a left-to-right battlefield)" % name)
		harness.check_equal(limit, size / 2.0, "%s camera limit is half the map" % name)
		harness.check(absf(zoom.x - (600.0 / size.y)) < 0.05,
				"%s zoom fits 600px of map height in the initial frame" % name)
		var lane_names: PackedStringArray = PackedStringArray()
		for lane in Array(spec["lanes"]):
			lane_names.append(str((lane as Dictionary)["name"]))
		harness.check(lane_names.size() == int(spec["expect_lane_count"]), "%s declares its lanes" % name)
		for lane_name in lane_names:
			harness.check(SWAP_LANES.has(lane_name), "%s lane '%s' has a rotation partner" % [name, lane_name])
		var neutral_names := {}
		for item in Array(spec["blue_buildings"]):
			var building: Dictionary = item
			if not TEAM_STRUCTURE_NAMES.has(str(building["base"])) and not FRIENDLY_STRUCTURE_NAMES.has(str(building["base"])):
				neutral_names[str(building["base"])] = true
		for listed in Array(spec["neutrals"]):
			harness.check(neutral_names.has(str(listed)), "%s neutral '%s' is actually placed" % [name, str(listed)])
		for key in neutral_names:
			harness.check(Array(spec["neutrals"]).has(key), "%s neutral '%s' is listed in map.neutrals" % [name, key])


# Blue is authored, red is derived. If anything could be authored on the red half,
# it could disagree with its own mirror, and the map would be unfair in a way no
# amount of QA afterwards would notice.
func _test_layout_authors_only_one_side(harness) -> void:
	var grid := LevelLayout.grid_cells(Vector2(2112, 1536), LevelLayout.TILE)
	for entry in LevelLayout.specs():
		var spec: Dictionary = entry
		var name := str(spec["name"])
		var size: Vector2 = spec["size"] as Vector2
		var authored_red := 0
		for item in Array(spec["blue_buildings"]):
			var authored: Dictionary = item
			# Lane towers are authored as a spot ALONG a lane (t/offset) rather than a
			# fixed point, and the forge resolves them; the authored-side check can only
			# say anything about entries that carry an explicit position.
			if not authored.has("pos"):
				continue
			var position: Vector2 = authored["pos"] as Vector2
			if position.x > size.x / 2.0 + BLUE_HALF_TOLERANCE:
				authored_red += 1
		harness.check_equal(authored_red, 0, "%s authors no building on the red half" % name)
		var authored_red_lanes := 0
		for lane in Array(spec["lanes"]):
			var points: PackedVector2Array = (lane as Dictionary)["points"] as PackedVector2Array
			if points.size() >= 2 and points[0].x > size.x / 2.0 + BLUE_HALF_TOLERANCE:
				authored_red_lanes += 1
		harness.check_equal(authored_red_lanes, 0, "%s authors no lane from the red half" % name)
		var authored_red_walls := 0
		for segment in Array(spec.get("wall_segments", [])):
			var from_cell: Vector2i = (segment as Dictionary)["from"] as Vector2i
			if from_cell.x > grid.x / 2.0:
				authored_red_walls += 1
		harness.check_equal(authored_red_walls, 0, "%s authors no wall segment on the red half" % name)


func _test_layout_geometry_helpers(harness) -> void:
	var size := Vector2(1024, 640)
	var polyline := PackedVector2Array([Vector2(128, 320), Vector2(512, 300), Vector2(920, 340)])
	var turned := LevelLayout.rotate_polyline(polyline, size)
	harness.check_equal(LevelLayout.rotate_polyline(turned, size), polyline, "rotating a lane twice returns the lane")
	harness.check(turned.size() == polyline.size(), "rotating a lane keeps its points")
	var river := LevelLayout.river_polyline(PackedVector2Array([Vector2(512, 320), Vector2(490, 160), Vector2(512, -32)]), size)
	var probe := Vector2(505, 210)
	harness.check(
			absf(LevelLayout.dist_to_polyline(probe, river) - LevelLayout.dist_to_polyline(
					LevelLayout.rotate_point(probe, size), river)) < 0.01,
			"the river is its own rotation twin")
	var cell := Vector2i(11, 19)
	var step := LevelLayout.GROUND_CELL
	var mirrored: Vector2i = LevelLayout.mirrored(cell, step, size)
	harness.check(LevelLayout.mirrored(mirrored, step, size) == cell, "the cell mirror is its own inverse")
	harness.check(absf(LevelLayout.patch_pair(cell, step, size, 32) - LevelLayout.patch_pair(mirrored, step, size, 32)) < 0.0001,
			"a cell and its mirrored twin get the same paving noise")
	var pair_agreement := 0
	for block in [32, 40, 64]:
		for x in range(24, 48):
			var here := Vector2i(x, 7)
			if LevelLayout.patch_pair(here, step, size, block) != LevelLayout.patch_pair(
					LevelLayout.mirrored(here, step, size), step, size, block):
				pair_agreement += 1
	harness.check_equal(pair_agreement, 0, "patch noise agrees across a mirrored pair at every block size")
	var clearings: Array[Dictionary] = [LevelLayout.blob(Vector2(200, 200), 96.0)]
	var blob_cells: Dictionary = LevelLayout.blob_cells(clearings, LevelLayout.TREE_CELL, size)
	var leaked := 0
	for key in blob_cells:
		if not blob_cells.has(LevelLayout.mirrored(key as Vector2i, LevelLayout.TREE_CELL, size)):
			leaked += 1
	harness.check_equal(leaked, 0, "a grove authored on the blue side includes its rotation twin")


# ---------------------------------------------------------------------------
# The grammar the forge paints with is read off the shipping maps, so these are
# the sources the shipping maps actually paint those layers with.
# ---------------------------------------------------------------------------

func _test_tile_grammar_covers_the_paint_layers(harness, rules: Dictionary) -> void:
	var expected := {"Ground": 0, "Grass": 1, "Grass Dark": 2, "Brick": 3, "Brick Old": 4,
			"Brick Square": 5, "Mud": 6, "Water": 7}
	for layer_name in expected:
		harness.check_equal(TileRules.dominant_source_id(rules, layer_name), int(expected[layer_name]),
				"the learned grammar maps the shipping maps' '%s' layer to source %d" % [layer_name, int(expected[layer_name])])
	var trees: Array = TileRules.source_weights(rules, "Trees")
	harness.check(trees.size() >= 1, "the Trees layer learns at least one species source (%d)" % trees.size())
	var heaviest := 0.0
	var heaviest_source := -1
	for entry in trees:
		var record: Dictionary = entry
		if float(record["total"]) > heaviest:
			heaviest = float(record["total"])
			heaviest_source = int(record["source_id"])
	# Measured off the shipping maps, not assumed: they paint their entire Trees layer
	# with source 0, their cluster sprite. That is why _grove_source keeps a grove
	# mostly one species — mixing in species the authors never used is what makes a
	# generated forest look like scattered bushes on a flat floor.
	harness.check_equal(heaviest_source, 0, "the shipping maps' dominant tree species is the cluster sprite (source 0)")
	var pick: Dictionary = TileRules.pick(rules, "Grass", 1, Vector2i(30, 30), {Vector2i(30, 30): true}, RandomNumberGenerator.new())
	harness.check(str(pick["tier"]) != "none", "a lone grass cell can still be tiled by the learned grammar")


# ---------------------------------------------------------------------------
# Forge it and read the QA report the forge itself produces
# ---------------------------------------------------------------------------

func _test_forged_map_is_symmetric_and_clean(harness, _rules: Dictionary) -> void:
	var report: Dictionary = MapForge.new().forge(_one_lane_spec(), "user://maps/")
	harness.check(bool(report["ok"]), "the forged map reports no validator errors: %s" % _describe(_report_errors(report)))
	for stats in (report["layers"] as Array):
		var entry: Dictionary = stats
		harness.check_equal(int(entry["none"]), 0, "%s has no cell the grammar could not tile" % str(entry["layer"]))
		harness.check(int(entry["painted"]) == int(entry["wanted"]), "%s paints everything the layout asked for" % str(entry["layer"]))
	for entry in (report["symmetry"] as Array):
		harness.check_equal(int(entry["unmirrored"]), 0, "%s coverage is closed under its own mirror (%s)" % [
				str(entry["layer"]), str(entry["mirror"])])
		harness.check_equal(int(entry["source_mismatch"]), 0, "%s keeps its sources mirrored" % str(entry["layer"]))
	for lane in (report["lanes"] as Array):
		var entry: Dictionary = lane
		harness.check(bool(entry["reachable"]), "%s lane walks end to end" % str(entry["lane"]))
		harness.check(str(entry["from_blocked"]) == "" and str(entry["to_blocked"]) == "",
				"%s lane gates are open" % str(entry["lane"]))
		# The report's own measure, in pixels, sampled across the corridor. One full
		# gameplay cell is the floor a unit can always pass through; the open road is
		# wider than that (checked in cells by _test_shipped_maps_are_walkable), and a
		# bridge is deliberately the narrow place on a lane, so this is the loose bound
		# that catches "a wall or building sealed the road", not a width target.
		harness.check(float(entry["narrowest"]) >= 96.0, "%s lane corridor is never narrower than one cell" % str(entry["lane"]))
	harness.check((report["crossings"] as Array).size() >= 1, "the forged map has a river crossing to fight over")
	var buildings: Array = report["buildings"]
	var sizes: Vector2 = _one_lane_spec()["size"] as Vector2
	var mirrored_names := {}
	for record in buildings:
		if str((record as Dictionary)["dir"]) == "blue":
			mirrored_names[str(LevelLayout.rotate_point(record["pos"] as Vector2, sizes))] = str(record["name"])
	var unmatched := 0
	for record in buildings:
		var entry: Dictionary = record
		if str(entry["dir"]) != "red":
			continue
		if not mirrored_names.has(str(entry["pos"])):
			unmatched += 1
	harness.check_equal(unmatched, 0, "every red building sits on a blue building's rotation twin")
	_cleanup("user://maps/left_right_one_lane_map.tscn")


func _test_forging_is_deterministic(harness, _rules: Dictionary) -> void:
	var spec := _one_lane_spec()
	var first: Dictionary = MapForge.new().forge(spec, "user://maps/")
	var second: Dictionary = MapForge.new().forge(spec, "user://maps/")
	harness.check_equal(str(first["signature"]), str(second["signature"]),
			"forging the same spec twice produces the same map, cell for cell")
	var other := MapForge.new()
	var fresh: Dictionary = other.forge(spec, "user://maps/")
	harness.check_equal(str(fresh["signature"]), str(first["signature"]),
			"a freshly built forge reproduces the map a previous forge built")
	_cleanup("user://maps/left_right_one_lane_map.tscn")


func _one_lane_spec() -> Dictionary:
	for entry in LevelLayout.specs():
		if int((entry as Dictionary)["expect_lane_count"]) == 1:
			return entry as Dictionary
	return {}


# The new game menu is the only thing that turns a click into a map name, and
# map_manager resolves that name from res://map/maps/<name>.tscn without a preload.
# A generated map nobody can select is not a feature, so the wiring is pinned here:
# four checkboxes in one button group, each mapping to a scene that exists.
func _test_new_game_menu_offers_the_left_right_maps(harness) -> void:
	var scene: PackedScene = load("res://ui/menus/new_game_menu.tscn")
	harness.check(scene != null, "the new game menu scene loads")
	if scene == null:
		return
	var menu = scene.instantiate()
	var expected := {
		"%3_lane_checkbox": "three_lane_map",
		"%1_lane_checkbox": "one_lane_map",
		"%left_right_1_lane_checkbox": "left_right_one_lane_map",
		"%left_right_3_lane_checkbox": "left_right_three_lane_map",
	}
	var missing := 0
	var wrong := 0
	for key in expected:
		var box: CheckBox = menu.get_node_or_null(key) as CheckBox
		if box == null:
			missing += 1
			continue
		for other in expected:
			var sibling: CheckBox = menu.get_node_or_null(other) as CheckBox
			if sibling != null:
				sibling.set_pressed_no_signal(other == key)
		if str(menu.get_selected_map()) != str(expected[key]):
			wrong += 1
		harness.check(ResourceLoader.exists("res://map/maps/%s.tscn" % str(expected[key])),
				"the map '%s' the menu offers is a scene in the repo" % str(expected[key]))
	menu.free()
	harness.check_equal(missing, 0, "the new game menu exposes all four map checkboxes")
	harness.check_equal(wrong, 0, "each map checkbox selects the map the generator writes")


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _errors(problems: Array) -> Array:
	var out: Array = []
	for problem in problems:
		if str((problem as Dictionary)["level"]) == "error":
			out.append(problem)
	return out


func _report_errors(report: Dictionary) -> Array:
	return _errors(report["problems"] as Array)


func _describe(problems: Array) -> String:
	if problems.is_empty():
		return ""
	var parts: PackedStringArray = []
	for problem in problems:
		parts.append(str((problem as Dictionary)["message"]))
	return " — " + "; ".join(parts)


func _blocked_cells(map: Node) -> Dictionary:
	var blocked := {}
	var walls: TileMapLayer = map.get_node_or_null("tiles/walls/Walls") as TileMapLayer
	if walls != null:
		for cell in walls.get_used_cells():
			blocked[cell as Vector2i] = "wall"
	var teams: Node = map.get_node_or_null("buildings")
	if teams != null:
		for team_dir in teams.get_children():
			for building in team_dir.get_children():
				var cell := Vector2i(((building as Node2D).position / float(LevelLayout.TILE)).floor())
				if not blocked.has(cell):
					blocked[cell] = str(building.name)
	return blocked


static func _reaches(from_cell: Vector2i, to_cell: Vector2i, blocked: Dictionary, grid: Vector2i) -> bool:
	if blocked.has(from_cell) or blocked.has(to_cell):
		return false
	var steps: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	var visited := {from_cell: true}
	var queue: Array[Vector2i] = [from_cell]
	var head := 0
	while head < queue.size():
		var here: Vector2i = queue[head]
		head += 1
		if here == to_cell:
			return true
		for step in steps:
			var next: Vector2i = here + step
			if next.x < 0 or next.y < 0 or next.x >= grid.x or next.y >= grid.y:
				continue
			if visited.has(next) or blocked.has(next):
				continue
			visited[next] = true
			queue.append(next)
	return false


# Widest free run, in whole 64px cells, measured perpendicular to the lane at
# every 16px along it. Returns the smallest such width, i.e. how narrow the lane
# ever gets.
static func _narrowest_free(lane: Line2D, blocked: Dictionary, grid: Vector2i) -> int:
	var points: PackedVector2Array = lane.points
	var worst := 999
	for i in range(points.size() - 1):
		var a: Vector2 = points[i]
		var b: Vector2 = points[i + 1]
		var direction := (b - a).normalized()
		var normal := Vector2(-direction.y, direction.x)
		var steps := maxi(1, int(ceil(a.distance_to(b) / 32.0)))
		for s in range(steps + 1):
			var here: Vector2 = a.lerp(b, float(s) / float(steps))
			var run := 0
			var widest := 0
			for offset in range(-4, 5):
				var probe: Vector2 = here + normal * float(offset) * float(LevelLayout.TILE)
				var cell := Vector2i((probe / float(LevelLayout.TILE)).floor())
				if blocked.has(cell) or cell.x < 0 or cell.y < 0 or cell.x >= grid.x or cell.y >= grid.y:
					run = 0
				else:
					run += 1
					widest = maxi(widest, run)
			worst = mini(worst, widest)
	return worst


# Blue and red building inventories compared by rotation position. A team
# structure's subtype IS its lane, and a lane's rotation partner is the swapped
# lane name, so "blue's tower_top_2 on top lane" is only fair if red has
# tower_bot_2 on bot lane in the mirrored square.
# A structure's name carries its lane ("tower_top_1", "barrack_bot"), and its
# rotation twin stands on the lane that name swaps to, so blue's tower_top_2 is only
# fair if red has tower_bot_2 in the mirrored square. Subtype is the lane too.
static func _lane_swapped(name: String) -> String:
	var parts: PackedStringArray = name.split("_")
	for i in range(parts.size()):
		if SWAP_LANES.has(parts[i]):
			parts[i] = str(SWAP_LANES[parts[i]])
	return "_".join(parts)


func _inventory(map: Node, size: Vector2) -> Dictionary:
	var blue := {}
	var red := {}
	for team in ["blue", "red"]:
		var team_node: Node = map.get_node_or_null("buildings/%s" % team)
		if team_node == null:
			continue
		for building in team_node.get_children():
			var position: Vector2 = (building as Node2D).position
			var record := {
				"name": str(building.name), "subtype": str(building.get("subtype")),
				"team": str(building.get("team")), "pos": position,
			}
			if team == "blue":
				blue[Vector2i(position.round())] = record
			else:
				red[Vector2i(position.round())] = record
	# Rotated with rotate_point's own arithmetic, not by rounding a cell index: a
	# tower placed at (949.1551, 862.7157) has its twin at (1162.8449, 673.2843), and
	# rounding the index of a rotated float lands on the wrong square half the time.
	var missing := 0
	var detail := ""
	for key in blue:
		var mine: Vector2 = (blue[key] as Dictionary)["pos"] as Vector2
		var twin := Vector2i((size - mine).round())
		if not red.has(twin):
			missing += 1
			if detail == "":
				detail = "%s at %s has no twin" % [str((blue[key] as Dictionary)["name"]), str(mine)]
	var red_only := 0
	for key in red:
		var mine_pos: Vector2 = (red[key] as Dictionary)["pos"] as Vector2
		var twin := Vector2i((size - mine_pos).round())
		if not blue.has(twin):
			red_only += 1
			continue
		var mine: Dictionary = red[key]
		var theirs: Dictionary = blue[twin]
		if _lane_swapped(str(mine["name"])) != str(theirs["name"]):
			red_only += 1
			continue
		var want := str(mine["subtype"])
		if SWAP_LANES.has(want):
			want = SWAP_LANES[want]
		if str(theirs["subtype"]) != want:
			red_only += 1
	return {"missing": missing, "red_only": red_only, "detail": detail}


# Painted decoration (everything except Walls) closed under the editors' mirror.
func _unmirrored_cells(map: Node, size: Vector2) -> int:
	var total := 0
	var paths: PackedStringArray = PackedStringArray([
			"tiles/ground/Ground", "tiles/ground/Grass", "tiles/ground/Grass Dark", "tiles/ground/Mud",
			"tiles/ground/Brick Old", "tiles/ground/Brick", "tiles/ground/Brick Square", "tiles/ground/Water",
			"tiles/trees/Trees"])
	for path in paths:
		var layer: TileMapLayer = map.get_node_or_null(path) as TileMapLayer
		if layer == null or layer.tile_set == null:
			continue
		var step := Vector2i(layer.tile_set.tile_size)
		for cell in layer.get_used_cells():
			var here: Vector2i = cell as Vector2i
			if layer.get_cell_source_id(TileBrush.mirrored_cell(here, step, size)) < 0:
				total += 1
	return total


func _cleanup(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
