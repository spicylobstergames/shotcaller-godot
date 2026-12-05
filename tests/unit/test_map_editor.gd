extends RefCounted

# =============================================================================
# Map editor tests (tests/unit/test_map_editor.gd)
# =============================================================================
# Covers the addons/map_editor/ plugin logic, which is editor-free RefCounted
# code specifically so it can be tested here:
#   - map_scaffold.gd: builds a contract-satisfying map scene tree
#   - map_validator.gd: checks a map against the runtime contract that
#     map_manager.gd / spawns.gd read by node path (map/README.md)
#
# The validator must accept the shipping maps (one-lane, three-lane) with zero
# errors, accept the scaffold with zero errors (including a save/load
# roundtrip through ResourceSaver), and catch each contract break it claims
# to catch. The scaffold's buildings must also carry their TEAM COLOR (the
# animation swap on sprites/body that this project uses — Unit.set_anim), and
# the roundtrip pins that sprite overrides INSIDE a building instance do not
# survive PackedScene.pack(), which is why the editor re-derives colors from
# each building's saved `team` (map/editor/map_editor.gd).
# =============================================================================

const Scaffold = preload("res://addons/map_editor/map_scaffold.gd")
const Validator = preload("res://addons/map_editor/map_validator.gd")
const OneLaneMap = preload("res://map/maps/one_lane_map.tscn")
const ThreeLaneMap = preload("res://map/maps/three_lane_map.tscn")
const CampaignMap = preload("res://map/maps/campaign_map.tscn")


func run(harness) -> void:
	_test_plugin_scripts_parse(harness)
	_test_scaffold_passes_validation(harness)
	_test_scaffold_structure(harness)
	_test_scaffold_ground_layers(harness)
	_test_scaffold_team_colors(harness)
	_test_write_and_reload_roundtrip(harness)
	_test_existing_maps_pass(harness)
	_test_error_detection(harness)
	_test_contract_gaps(harness)
	_test_warning_detection(harness)


# ---------------------------------------------------------------------------
# The plugin/dock layer itself parses (the dock is editor-only and otherwise
# untested headless; a native-class shadow here killed the plugin once while
# the scaffold/validator suites stayed green — import.log's SCRIPT ERROR
# check in run_suite.sh is the other backstop).
# ---------------------------------------------------------------------------

func _test_plugin_scripts_parse(harness) -> void:
	harness.check(load("res://addons/map_editor/map_editor_plugin.gd") != null,
			"map_editor_plugin.gd compiles (no native-class shadow)")
	harness.check(load("res://addons/map_editor/editor_dock.gd") != null,
			"editor_dock.gd compiles")


# ---------------------------------------------------------------------------
# Scaffold output is contract-clean
# ---------------------------------------------------------------------------

func _test_scaffold_passes_validation(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var problems: Array = Validator.new().validate(map)
	harness.check_equal(_errors(problems).size(), 0,
			"scaffold validates with zero errors%s" % _describe(problems))
	map.free()


func _test_scaffold_structure(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var v := Validator.new()

	# Root script + fog + tile layers with real TileSets, nothing pre-painted.
	harness.check(map is BaseMap, "scaffold root script is BaseMap")
	harness.check(map.get_node("fog") is CanvasModulate, "scaffold fog is CanvasModulate")
	harness.check(map.get_node("zoom_out_sprite") is Sprite2D, "scaffold ships the minimap zoom_out_sprite")
	harness.check(map.get_node("tiles/ground/Ground").tile_set != null, "scaffold Ground layer has a tile_set")
	harness.check(map.get_node("tiles/walls/Walls").tile_set != null, "scaffold Walls layer has a tile_set")
	harness.check(map.get_node("tiles/trees/Trees").tile_set != null, "scaffold Trees layer has a tile_set")
	harness.check(map.get_node("tiles/ground/Ground").get_used_cells().is_empty(),
			"scaffold Ground layer starts empty (user paints from scratch)")

	# Lanes: exactly the default mid lane, with its walk path.
	var lanes: Node = map.get_node("lanes")
	harness.check_equal(lanes.get_child_count(), 1, "scaffold has exactly one lane")
	var mid: Node = lanes.get_node_or_null("mid")
	harness.check(mid != null, "scaffold lane is named 'mid'")
	if mid != null:
		harness.check_equal(mid.get_point_count(), Scaffold.default_lane_points().size(),
				"scaffold mid lane carries its default walk path")

	# Buildings: red team is tagged red, blue relies on the Unit default,
	# every building's subtype names a real lane, neutrals are present, and
	# blacksmiths carry the closest_tree marker lumberjack hiring reads.
	harness.check_equal(map.get_node("buildings/red/castle").get("team"), "red",
			"scaffold red castle team is 'red'")
	harness.check_equal(map.get_node("buildings/blue/castle").get("team"), "blue",
			"scaffold blue castle team is 'blue'")

	var lane_names := {"mid": true}
	var structure_mismatches := 0
	var neutral_mismatches := 0
	for team_node_path in ["buildings/blue", "buildings/red"]:
		for building in map.get_node(team_node_path).get_children():
			var subtype = building.get("subtype")
			if building.name in ["castle", "barrack", "tower"]:
				# Team structures carry their lane assignment as subtype.
				if not lane_names.has(subtype):
					structure_mismatches += 1
			elif subtype != "backwood":
				# Neutrals carry the special conquerable-building subtype.
				neutral_mismatches += 1
	harness.check_equal(structure_mismatches, 0,
			"every scaffold structure subtype names a lane")
	harness.check_equal(neutral_mismatches, 0,
			"every scaffold neutral building uses the 'backwood' subtype")

	var missing_neutrals := 0
	var missing_closest_tree := 0
	for team in ["blue", "red"]:
		var team_node: Node = map.get_node("buildings/" + team)
		for neutral in ["blacksmith", "camp"]:
			if team_node.get_node_or_null(neutral) == null:
				missing_neutrals += 1
		var blacksmith: Node = team_node.get_node_or_null("blacksmith")
		if blacksmith != null and blacksmith.get_node_or_null("closest_tree") == null:
			missing_closest_tree += 1
	harness.check_equal(missing_neutrals, 0, "scaffold ships blacksmith + camp for both teams")
	harness.check_equal(missing_closest_tree, 0, "scaffold blacksmiths carry closest_tree markers")

	map.free()


# ---------------------------------------------------------------------------
# A new map's buildings carry their team COLOR, not just their team metadata.
# Every building scene ships the blue "default" animation and the recolor
# normally happens at runtime (Unit.setup_team -> set_anim), so a scaffold that
# only sets `team` walks into the editor all blue — red castle included. The
# expectations below are the shipping maps' own convention (checked against
# one_lane_map.tscn at the end of this test), not an invention: red structures
# animate "red", neutrals "neutral", blue stays "default".
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Ground layers: a new map starts with ONE layer per ground texture, named and
# ordered like the shipping maps' tiles/ground, all sharing the shipping maps'
# one ground TileSet. The split is about DRAW ORDER and authoring
# organization — which layer a stroke lands on and what covers what — not about
# restricting which tiles a layer may paint. Terrain autotiling only works
# inside one layer, which is why the mixed "Ground" layer stays first.
# ---------------------------------------------------------------------------

func _test_scaffold_ground_layers(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var ground: Node = map.get_node("tiles/ground")

	harness.check_equal(ground.get_child_count(), Scaffold.GROUND_LAYERS.size(),
			"tiles/ground holds one TileMapLayer per ground texture, not a single 'Ground'")
	for i in Scaffold.GROUND_LAYERS.size():
		var wanted: String = Scaffold.GROUND_LAYERS[i]
		var child: Node = ground.get_child(i)
		harness.check_equal(child.name, wanted, "ground layer %d is named '%s' as the shipping maps name it" % [i, wanted])
		harness.check(child is TileMapLayer, "ground layer '%s' is a TileMapLayer" % wanted)
		harness.check(child.get_used_cells().is_empty(), "ground layer '%s' starts empty (user paints from scratch)" % wanted)
		if child is TileMapLayer:
			harness.check((child as TileMapLayer).tile_set != null, "ground layer '%s' has a tile_set" % wanted)

	# One shared TileSet, per layer: a new map paints with the shipping maps'
	# tiles instead of inventing a palette per layer, and every layer can place
	# any ground tile.
	var base_set = (map.get_node("tiles/ground/Ground") as TileMapLayer).tile_set
	var shared := true
	for wanted in Scaffold.GROUND_LAYERS:
		var layer := map.get_node("tiles/ground/" + wanted) as TileMapLayer
		shared = shared and layer.tile_set == base_set
	harness.check(shared, "every ground layer paints with the same ground TileSet")
	harness.check(base_set != null and base_set.get_source_count() > 1,
			"that TileSet is the shipping maps' multi-atlas ground TileSet, not a per-layer stub")

	# Water is translucent in every shipping map (modulate alpha ~0.5), which is
	# how the authoring convention lets water read as water over the ground under
	# it; the scaffold keeps that convention.
	var water := map.get_node("tiles/ground/Water") as TileMapLayer
	harness.check(water != null and water.modulate.a < 1.0,
			"the scaffold's Water layer is translucent, like the shipping maps' Water layer")

	# A new map's ground layers are the shipping map's ground layers: same names,
	# same starting order, so nobody has to rebuild the structure to match.
	var shipped: Node = OneLaneMap.instantiate()
	harness.check_equal(_ground_names(map), _ground_names(shipped),
			"a scaffolded map's tiles/ground matches one_lane_map.tscn's names and order")
	shipped.free()
	map.free()


func _ground_names(map: Node) -> Array[String]:
	var names: Array[String] = []
	for child in map.get_node("tiles/ground").get_children():
		names.append(child.name)
	return names


func _test_scaffold_team_colors(harness) -> void:
	var expectations := {
		"buildings/blue/castle": "default",
		"buildings/blue/barrack": "default",
		"buildings/blue/tower": "default",
		"buildings/blue/blacksmith": "neutral",
		"buildings/blue/camp": "neutral",
		"buildings/red/castle": "red",
		"buildings/red/barrack": "red",
		"buildings/red/tower": "red",
		"buildings/red/blacksmith": "neutral",
		"buildings/red/camp": "neutral",
	}
	var map: Node = Scaffold.new().build_map()
	var wrong := PackedStringArray()
	var no_frames := PackedStringArray()
	for building_path in expectations:
		var wanted: String = expectations[building_path]
		var sprite := map.get_node_or_null(building_path + "/sprites/body") as AnimatedSprite2D
		if sprite == null:
			no_frames.append("%s/sprites/body missing" % building_path)
			continue
		if sprite.sprite_frames == null or not sprite.sprite_frames.has_animation(wanted):
			no_frames.append("%s has no '%s' frames" % [building_path, wanted])
		elif sprite.animation != wanted:
			wrong.append("%s='%s' want '%s'" % [building_path, sprite.animation, wanted])
	harness.check_equal(wrong.size(), 0,
			"scaffold buildings show their team color%s" % _list(wrong))
	# A color that the sprite has no frames for is not a color: AnimatedSprite2D
	# ignores an unknown animation name, which would put the building back to
	# whatever it shipped.
	harness.check_equal(no_frames.size(), 0,
			"every scaffold team color is a real animation in its SpriteFrames%s"
			% _list(no_frames))
	map.free()

	var shipping: Node = (OneLaneMap as PackedScene).instantiate()
	harness.check_equal(_body_animation(shipping, "buildings/red/castle"), "red",
			"shipping one_lane_map stores its red castle as 'red'")
	harness.check_equal(_body_animation(shipping, "buildings/blue/castle"), "default",
			"shipping one_lane_map stores its blue castle as 'default'")
	harness.check_equal(_body_animation(shipping, "buildings/blue/blacksmith"), "neutral",
			"shipping one_lane_map stores its neutrals as 'neutral'")
	shipping.free()


func _test_write_and_reload_roundtrip(harness) -> void:
	var path := "user://map_editor_roundtrip.tscn"
	var err: int = Scaffold.new().write_map(path)
	harness.check_equal(err, OK, "write_map saves the scaffold to disk")
	if err == OK:
		var packed = load(path)
		if packed != null:
			var reloaded: Node = (packed as PackedScene).instantiate()
			var problems: Array = Validator.new().validate(reloaded)
			harness.check_equal(_errors(problems).size(), 0,
					"reloaded scaffold still validates with zero errors%s" % _describe(problems))
			# Instance internals must stay owned by their building instance —
			# flattening them into the map scene caused load-time name-clash
			# errors ("buildings/blue/castle/hud") on the first scaffold use.
			var castle: Node = reloaded.get_node("buildings/blue/castle")
			var hud: Node = castle.get_node_or_null("hud")
			harness.check(hud != null and hud.get_owner() == castle,
					"reloaded castle keeps its hud owned by the instance (no flattening)")
			# Genuine additions to an instance stay owned by the map scene,
			# mirroring the shipping maps' editable-instance overrides.
			var closest: Node = reloaded.get_node_or_null("buildings/blue/blacksmith/closest_tree")
			harness.check(closest != null and closest.get_owner() == reloaded,
					"reloaded closest_tree stays owned by the map scene (editable addition)")
			# Color is NOT a saved sprite override on this path. PackedScene.pack()
			# writes overrides only for nodes the packed root OWNS, and a building
			# instance's sprites belong to the instance, so the scaffold's red
			# sprites do not round-trip (measured on 4.7.2: animation, visible and
			# z_index on a grandchild are all dropped; only the instance ROOT's
			# position/team/subtype survive). The durable color source is `team` on
			# the instance root, which the editor and the game re-derive sprites
			# from (map_editor.gd _sync_building_team_visuals, Unit.setup_team).
			# Pinned as 'default' so a Godot change that DOES persist sprite
			# overrides shows up here instead of silently diverging.
			var red_castle: Node = reloaded.get_node("buildings/red/castle")
			harness.check_equal(red_castle.get("team"), "red",
					"reloaded red castle keeps team 'red' (the durable color source)")
			harness.check_equal(_body_animation(reloaded, "buildings/red/castle"), "default",
					"instance-internal sprite overrides do not survive pack()")
			reloaded.free()
		else:
			harness.check(false, "reloaded scaffold scene could be loaded")
	DirAccess.remove_absolute(path)


# ---------------------------------------------------------------------------
# The validator accepts the shipping maps (including campaign_map, which
# legitimately ships blue-only — a missing team directory is a warning)
# ---------------------------------------------------------------------------

func _test_existing_maps_pass(harness) -> void:
	for entry in [["one_lane_map", OneLaneMap], ["three_lane_map", ThreeLaneMap],
			["campaign_map", CampaignMap]]:
		var map: Node = (entry[1] as PackedScene).instantiate()
		var problems: Array = Validator.new().validate(map)
		harness.check_equal(_errors(problems).size(), 0,
				"%s validates with zero errors%s" % [entry[0], _describe(problems)])
		if not problems.is_empty():
			print("  [%s] warnings: %s" % [entry[0], _describe(problems)])
		map.free()


# ---------------------------------------------------------------------------
# Each error check catches its contract break
# ---------------------------------------------------------------------------

func _test_error_detection(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var v := Validator.new()

	# Missing fog node — map_manager.map_loaded() dereferences map.fog.
	map.get_node("fog").free()
	harness.check(_has_problem(v.validate(map), "error", "fog"), "missing fog node is an error")

	# Missing red castle — the win condition.
	map.get_node("buildings/red/castle").free()
	harness.check(_has_problem(v.validate(map), "error", "castle"), "missing red castle is an error")

	# Lane with a single point — no walkable path.
	var mid: Line2D = map.get_node("lanes/mid")
	mid.points = PackedVector2Array([Vector2.ZERO])
	harness.check(_has_problem(v.validate(map), "error", "points"), "single-point lane is an error")

	# Subtype naming no lane — WalkLane cannot plan against it.
	map.get_node("buildings/blue/tower").set("subtype", "nope")
	harness.check(_has_problem(v.validate(map), "error", "subtype"), "unknown-lane building subtype is an error")

	# Team-colored structure with the wrong team — corrupts WorldState
	# player/enemy building lists in map_manager.setup_buildings().
	map.get_node("buildings/red/barrack").set("team", "blue")
	harness.check(_has_problem(v.validate(map), "error", "team"), "mis-teamed barrack is an error")

	# Missing lanes node — spawns.gd and WalkLane read lanes/<name>.
	map.get_node("lanes").free()
	harness.check(_has_problem(v.validate(map), "error", "lanes"), "missing lanes node is an error")

	# TileMapLayer without a TileSet.
	map.get_node("tiles/ground/Ground").tile_set = null
	harness.check(_has_problem(v.validate(map), "error", "tile_set"), "TileMapLayer without tile_set is an error")

	map.free()


# ---------------------------------------------------------------------------
# Regression tests for contract gaps found in adversarial review
# ---------------------------------------------------------------------------

func _test_contract_gaps(harness) -> void:
	var v := Validator.new()

	# spawns.gd hardcodes the "mid" lane for leader spawning (unless the map
	# has exactly top/mid/bot); without it, leader spawn crashes at runtime.
	var no_mid: Node = Scaffold.new().build_map()
	no_mid.get_node("lanes/mid").name = "top"
	harness.check(_has_problem(v.validate(no_mid), "error", "no lane named"),
			"map without a 'mid' lane is an error (spawns.gd leader crash)")
	no_mid.free()

	# Exactly three lanes with non top/mid/bot names would send three-lane
	# leader spawning to nonexistent lanes.
	var misnamed: Node = Scaffold.new().build_map()
	misnamed.get_node("lanes/mid").name = "a"
	for extra_lane_name in ["b", "c"]:
		var lane := Line2D.new()
		lane.name = extra_lane_name
		lane.points = PackedVector2Array([Vector2.ZERO, Vector2(10, 10)])
		misnamed.get_node("lanes").add_child(lane)
	harness.check(_has_problem(v.validate(misnamed), "warning", "not named top/mid/bot"),
			"three misnamed lanes warn (three-lane leader spawning assumes top/mid/bot)")
	misnamed.free()

	# setup_buildings treats every child of 'buildings' as a team directory.
	var stray: Node = Scaffold.new().build_map()
	var extra := Node2D.new()
	extra.name = "extra"
	stray.get_node("buildings").add_child(extra)
	harness.check(_has_problem(v.validate(stray), "error", "unexpected child"),
			"stray node under 'buildings' is an error (setup_buildings error spam)")
	stray.free()

	# The editors offer tiles/ground's TileMapLayer children as the paint-target
	# list, in tree order. A node in there that is not a TileMapLayer would show
	# up as a layer the tool then refuses to paint, so it is a contract break,
	# not decoration. (TileBrush.paintable_layers skips it; the validator says why.)
	var stray_ground: Node = Scaffold.new().build_map()
	var decor := Node2D.new()
	decor.name = "Decor"
	stray_ground.get_node("tiles/ground").add_child(decor)
	harness.check(_has_problem(v.validate(stray_ground), "error", "must be a TileMapLayer"),
			"a non-TileMapLayer inside tiles/ground is an error (it would appear as an unpaintable layer)")
	stray_ground.free()

	# The per-texture ground layers themselves are legal in any number and any
	# order — the reorder is the author's — so a renamed/reordered set must still
	# validate clean, as long as the base 'Ground' layer survives.
	var reordered: Node = Scaffold.new().build_map()
	var ground_container: Node = reordered.get_node("tiles/ground")
	ground_container.move_child(ground_container.get_node("Water"), 1)
	ground_container.get_node("Grass").name = "Grass_Wet"
	var reordered_problems: Array = v.validate(reordered)
	harness.check(_errors(reordered_problems).is_empty(),
			"a reordered/renamed tiles/ground still validates (%s)" % _describe(reordered_problems))
	harness.check_equal(_ground_names(reordered)[1], "Water", "the reorder is visible in the tree the map saves")
	reordered.free()

	# Duplicate building names silently shadow each other via get_node. The
	# Node API cannot create them (add_child and the name setter both
	# auto-dedupe), so the fixture goes through the scene loader — the same
	# path a text-edited .tscn takes.
	var fixture_path := "user://map_editor_dupe_fixture.tscn"
	var fixture := FileAccess.open(fixture_path, FileAccess.WRITE)
	fixture.store_string(DUPE_FIXTURE_SCENE)
	fixture.close()
	var packed = load(fixture_path)
	if packed != null:
		var dupe_map: Node = (packed as PackedScene).instantiate()
		harness.check(_has_problem(v.validate(dupe_map), "warning", "duplicate"),
				"duplicate building names warn (get_node resolves only the first)")
		dupe_map.free()
	else:
		harness.check(false, "duplicate-name fixture loads")
	DirAccess.remove_absolute(fixture_path)

	# navigation.gd grids the WALLS layer's cells by base_map's tile_size;
	# a mismatching walls TileSet cell size blocks the wrong pathfinding
	# cells. (Ground/trees TileSets are visual and may differ — shipping
	# maps run an (8, 8) ground cell size against tile_size 64.)
	var bad_tile_size: Node = Scaffold.new().build_map()
	bad_tile_size.set("tile_size", 32)
	harness.check(_has_problem(v.validate(bad_tile_size), "error", "walls TileMapLayer cell size"),
			"walls TileSet cell size mismatching tile_size is an error")
	bad_tile_size.free()

	# base_map.gd's tile_size is untyped: a float value must still be checked,
	# not silently skipped.
	var float_tile_size: Node = Scaffold.new().build_map()
	float_tile_size.set("tile_size", 64.0)
	harness.check(not _has_problem(v.validate(float_tile_size), "error", "walls TileMapLayer cell size"),
			"float tile_size equal to walls cell size does not error")
	float_tile_size.free()

	# The minimap's zoomed-out view degrades silently without this sprite.
	var no_zoom: Node = Scaffold.new().build_map()
	no_zoom.get_node("zoom_out_sprite").free()
	harness.check(_has_problem(v.validate(no_zoom), "warning", "zoom_out_sprite"),
			"missing zoom_out_sprite is a warning")
	no_zoom.free()


# ---------------------------------------------------------------------------
# Optional features degrade to warnings
# ---------------------------------------------------------------------------

func _test_warning_detection(harness) -> void:
	var map: Node = Scaffold.new().build_map()
	var v := Validator.new()

	map.get_node("buildings/blue/blacksmith").free()
	harness.check(_has_problem(v.validate(map), "warning", "blacksmith"),
			"missing blue blacksmith is a warning (shop degrades)")

	map.get_node("buildings/red/camp").free()
	harness.check(_has_problem(v.validate(map), "warning", "camp"),
			"missing red camp is a warning (camp hiring degrades)")

	map.get_node("buildings/red/blacksmith/closest_tree").free()
	harness.check(_has_problem(v.validate(map), "warning", "closest_tree"),
			"blacksmith without closest_tree is a warning (lumberjack hiring degrades)")

	map.free()


# Minimal hand-authored-style map whose blue team has two nodes named "tower"
# — exercises the duplicate-name warning through the scene loader.
const DUPE_FIXTURE_SCENE := """[gd_scene format=3]

[ext_resource type="Script" path="res://map/maps/base_map.gd" id="1"]

[node name="map" type="Node2D"]
script = ExtResource("1")

[node name="fog" type="CanvasModulate" parent="."]

[node name="lanes" type="Node2D" parent="."]

[node name="mid" type="Line2D" parent="lanes"]
points = PackedVector2Array(0, 0, 10, 10)

[node name="buildings" type="Node2D" parent="."]

[node name="blue" type="Node2D" parent="buildings"]

[node name="tower" type="Node2D" parent="buildings/blue"]

[node name="tower" type="Node2D" parent="buildings/blue"]

[node name="red" type="Node2D" parent="buildings"]
"""


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _errors(problems: Array) -> Array:
	return problems.filter(func(p): return p.level == "error")


func _has_problem(problems: Array, level: String, needle: String) -> bool:
	for problem in problems:
		if problem.level == level and problem.message.contains(needle):
			return true
	return false


func _describe(problems: Array) -> String:
	if problems.is_empty():
		return ""
	var parts := []
	for problem in problems:
		parts.append("[%s] %s" % [problem.level, problem.message])
	return " — " + "; ".join(PackedStringArray(parts))


func _list(items: PackedStringArray) -> String:
	if items.is_empty():
		return ""
	return " — " + ", ".join(items)


# The animation a building's main sprite is showing — in this project the team
# color IS an animation swap on sprites/body (Unit.set_anim, and the animation
# overrides the shipping maps store on their building instances).
func _body_animation(map: Node, building_path: String) -> String:
	var sprite := map.get_node_or_null(building_path + "/sprites/body") as AnimatedSprite2D
	if sprite == null:
		return "<missing sprite>"
	return sprite.animation
