extends "res://addons/map_editor/map_scaffold.gd"

# =============================================================================
# Map forge — the generator half (tools/map_forge/map_forge.gd)
# =============================================================================
# level_layout.gd says what is on the map and where. tile_rules.gd says which tile
# the maps' author would have put on a cell. This file turns both into a scene the
# game can play, through the same editor-free APIs both map editors already use:
# MapScaffold's skeleton (root, tiles, fog, lanes, zoom_out_sprite), BuildingLogic's
# metadata, TileBrush's cell math and MapValidator's contract check. A forged map is
# therefore the same KIND of scene a human makes in the editor dock or in the
# in-game editor, and it opens in both afterwards for hand-polishing.
#
# It is a subclass of the scaffold rather than a scene writer of its own because the
# scaffold is the code path the editors already share for making a playable map
# skeleton: overriding _build_buildings/_build_lanes and painting cells is enough,
# and nothing about the game's map contract gets duplicated or guessed at.
#
# Two things make the output read as a hand-made level instead of a generated one:
#
#  1. Symmetry. Every feature is authored once on the blue side and emitted with its
#     180-degree twin (level_layout.gd), because a MOBA map is fair when it survives
#     being overlaid with itself rotated half a turn — and the shipping maps follow
#     the same convention (blue tower_top_1 at (158,412) pairs with red tower_bot_1
#     at (1948,1700) on their 2112x2112 map). Red is never authored, so it cannot
#     drift from blue.
#
#  2. The tiles. Cells are painted from the neighbour-mask tables learned out of the
#     shipping maps, so a road gets the same variegated Brick / Brick Old / Brick
#     Square mix, a grove gets cluster tiles inside and single trees on its edge, and
#     a wall gets the correct corner and end pieces — because that is literally how
#     the author's autotiling chose them, and the tables say so.
#
# Painting is two-pass by necessity: a region's cell SET is decided first and
# symmetrically, and only afterwards is each cell's tile chosen from the masks of the
# finished set. Picking tiles while painting would make a cell's tile depend on paint
# order, and a mirrored map would then tile differently on each side.
#
# Run headless:  ./tools/map_forge/run_map_forge.sh [godot] [--maps one,three]
#               [--out res://map/maps/]
# The QA report at the end is the part to read: validator problems, per-lane
# connectivity, narrowest corridor widths, per-layer cell counts with the tile-grammar
# tier each cell came from, and the symmetry coverage of every layer.
# =============================================================================

const LevelLayout := preload("res://tools/map_forge/level_layout.gd")
const TileRules := preload("res://tools/map_forge/tile_rules.gd")
const TileBrush := preload("res://addons/map_editor/tile_brush_logic.gd")
const MapValidator := preload("res://addons/map_editor/map_validator.gd")

# BuildingLogic is inherited from MapScaffold (it preloads it already), so naming it
# again here is a parse error, not a convenience.
const MAPS_DIR := "res://map/maps/"

# The three paving textures the shipping maps' roads are actually made of.
const PAVED_LAYERS: PackedStringArray = ["Brick Old", "Brick", "Brick Square"]

const BLACKSMITH_SCENE := preload("res://unit/buildings/blacksmith.tscn")
const CAMP_SCENE := preload("res://unit/buildings/camp.tscn")
const CHURCH_SCENE := preload("res://unit/buildings/church.tscn")
const LUMBERMILL_SCENE := preload("res://unit/buildings/lumbermill.tscn")
const MINE_SCENE := preload("res://unit/buildings/mine.tscn")
const OUTPOST_SCENE := preload("res://unit/buildings/outpost.tscn")

# Tiling past the playfield. The shipping maps' own tile coverage runs past
# map.size, and a mirrored edge cell lands outside the playfield too, so the margin
# has to exist on both sides for the mirror to stay closed.
const GROUND_MARGIN := 64

const LANE_HALF := 70.0           # the paved corridor: ~2.2 gameplay cells, which is the
#                                   width the shipping maps' roads actually measure
const LANE_CORE_HALF := 64.0      # the heart of it, for reporting how wide a lane really is
const TRAIL_HALF := 9.0           # a jungle trail is a footpath; mud is 1.5% of the shipping maps
const TREE_LANE_CLEAR := 84.0     # trees never grow in the road: the paved corridor is 70px
                                  # half-width, so one 24px tree cell is the margin
const TREE_BORDER_DEPTH := 120.0
const TREE_BUILDING_CLEAR := 48.0 # no tree inside a building's own 64px cell, but growth right
                                  # up to a base wall is what makes a base look settled rather
                                  # than planted in an empty field; 116px of clearance was what
                                  # ate most of this map's interior forest
const WALL_LANE_CLEAR := 96.0     # a wall may not narrow a lane below two gameplay cells
const WALL_BUILDING_CLEAR := 48.0
const DECK_REACH := 118.0         # how far a bridgehead plaza spreads off a crossing
const RIVER_BANK_DEPTH := 10.0    # mud banks either side of the water
const BORDER_DEPTH := 96.0        # organic grass_dark rim, like the shipping maps'
const BUILDING_CELL := 64.0       # a building blocks its own 64px cell

# Noise thresholds. Everything here is LevelLayout.patch() — deterministic
# patch-sized hash values, not rng draws — so the SAME cell asked about twice gets
# the same answer, which is what makes the output reproducible, and so paving,
# courtyards and jungle clearings come out as PATCHES rather than salt-and-pepper.
# These are not taste settings: they are solved against the shipping three_lane_map's
# own painted cells (measured with map_lab --inspect on a 264x264 ground grid), where
# Grass is 36%, Grass Dark 30%, paved 28%, Water 3% and Mud 1.5%. Mud at 13% or dark
# grass at 62% is the difference between a battlefield and a floor plan, and the two
# numbers that get it wrong are mud width and what "dark grass" is allowed to cover.
const MUD_PATCH_NOISE := 0.975     # a muddy clearing inside a grove or a field
const TREE_CLEARING_NOISE := 0.92  # trees thin out so a forest has gaps
const CANOPY_SPECKLE := 0.82       # grass comes back under a grove: measured 36% grass
                                   # against 30% grass_dark on the shipping map
const BUILDING_PAD := 32.0         # the paved pad a base building stands on
const BASE_BAND := 100.0           # a base's paved ring, just inside its wall
const GROVE_DOMINANT := 0.74       # the share of a grove that is its dominant species
const NOISE_ROAD := 32            # patch size for road paving
const NOISE_COMPOUND := 64        # coarser paving blocks inside a base
const GROVE_BLOCK := 120          # a tree grove is one species per 120px block

const NEIGHBOURS4: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]

var _spec: Dictionary = {}
var _rules: Dictionary = {}
var _rng := RandomNumberGenerator.new()
var _layers: Dictionary = {}
var _wall_cells: Dictionary = {}
var _buildings: Array = []
var _lanes: Array = []
var _trails: Array = []
var _river: PackedVector2Array = PackedVector2Array()
var _crossings: Array = []
var _layer_stats: Array = []
var _allow_props := true


# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

# Build one map and save it, then read the saved file back and report on it. The
# report is built from the RELOADED scene, not from the nodes that were just built
# and freed, so nothing in it can be a claim about a scene that never got saved.
func forge(spec: Dictionary, out_dir: String = MAPS_DIR) -> Dictionary:
	_spec = spec
	var path := "%s%s.tscn" % [out_dir, str(spec["name"])]
	_write(path)
	if not ResourceLoader.exists(path):
		# The props layer is the only part of a forged map that borrows a resource
		# from a shipping scene. If a save ever fails, lose the decoration, not the map.
		_allow_props = false
		_write(path)
	if not ResourceLoader.exists(path):
		print("FORGE FAILED: could not save %s" % path)
		return {"path": path, "ok": false, "problems": [], "lanes": [], "layers": []}
	return verify(path)


func _write(path: String) -> void:
	_buildings = []
	_wall_cells = {}
	_layers = {}
	_layer_stats = []
	_lanes = []
	_trails = []
	_crossings = []
	_river = PackedVector2Array()
	_rng = RandomNumberGenerator.new()
	_rng.seed = int(_spec["seed"])
	if _rules.is_empty():
		_rules = TileRules.learn()
	write_map(path)


func forge_all(out_dir: String = MAPS_DIR) -> Array[Dictionary]:
	var reports: Array[Dictionary] = []
	for spec in LevelLayout.specs():
		reports.append(forge(spec, out_dir))
	return reports


# ---------------------------------------------------------------------------
# Scene assembly (the scaffold's build_map, with the design hung off it)
# ---------------------------------------------------------------------------

func build_map() -> Node2D:
	if _spec.is_empty():
		_spec = LevelLayout.three_lane()
	_prepare_geometry()
	var map: Node2D = super.build_map()
	_apply_contract(map)
	_collect_layers(map)
	# Walls first, because a grove has to know where the walls are before it can
	# avoid them, and a wall has to know where the buildings are before it can gate.
	_build_wall_plan()
	var sets := _level_sets()
	_paint_ground(sets)
	_paint_water(sets)
	_paint_trees(sets)
	_paint_walls()
	_add_props(map)
	_add_closest_tree_markers(map)
	# The scaffold frees the map before saving, so no reference outlives this call.
	_layers = {}
	_wall_cells = {}
	return map


# map.mid / map.half_tile_size are initialised from the DEFAULT size of the script,
# so a map that exports a different size has to restate them: with a 1536x1024 map
# left holding the defaults, everything that reads map.mid would be off by 256px.
func _apply_contract(map: Node2D) -> void:
	var base_map := map as BaseMap
	if base_map == null:
		return
	var size: Vector2 = _spec["size"] as Vector2
	base_map.size = size
	base_map.mid = size / 2.0
	base_map.tile_size = LevelLayout.TILE
	base_map.half_tile_size = LevelLayout.TILE / 2
	base_map.camera_limit = _spec["camera_limit"] as Vector2
	base_map.zoom_limit = _spec["zoom_limit"] as Vector2
	base_map.neutrals = Array(_spec["neutrals"])
	var zoom_out := map.get_node_or_null("zoom_out_sprite") as Sprite2D
	if zoom_out != null:
		zoom_out.position = size / 2.0


# Lanes are Line2D points, and spawns.gd takes each lane's first/last point as the
# two teams' spawn points, so the stored order is blue -> red for every lane.
func _build_lanes(map: Node) -> void:
	var lanes := Node2D.new()
	lanes.name = "lanes"
	lanes.visible = false
	lanes.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	map.add_child(lanes)
	for entry in Array(_spec["lanes"]):
		var lane_spec: Dictionary = entry
		var lane := Line2D.new()
		lane.name = str(lane_spec["name"])
		lane.points = lane_spec["points"] as PackedVector2Array
		lane.default_color = LANE_COLOR
		lane.width = 8.0
		lanes.add_child(lane)


func _build_buildings(map: Node) -> void:
	var size: Vector2 = _spec["size"] as Vector2
	var three_lanes := int(_spec["expect_lane_count"]) == 3
	var buildings := Node2D.new()
	buildings.name = "buildings"
	buildings.y_sort_enabled = true
	buildings.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	map.add_child(buildings)

	var teams: Dictionary = {}
	for team_dir in BuildingLogic.TEAM_DIRECTORIES:
		var team_node := Node2D.new()
		team_node.name = str(team_dir)
		team_node.y_sort_enabled = true
		buildings.add_child(team_node)
		teams[str(team_dir)] = team_node

	for entry in Array(_spec["blue_buildings"]):
		var item: Dictionary = entry
		var base_name := str(item["base"])
		var lane := str(item.get("lane", DEFAULT_LANE_NAME))
		var position: Vector2 = _building_position(item, lane)
		_place_building(teams["blue"] as Node, base_name,
				_building_name(base_name, lane, item, three_lanes), position, lane, "blue")

		# The whole red side is blue's rotation. Rotating blue's TOP-lane building
		# lands on red's BOT lane, which is how the shipping three-lane map names
		# its own buildings, so the lane suffix has to flip with the side.
		var red_lane := mirrored_lane_name(lane)
		var red_position := LevelLayout.rotate_point(position, size)
		_place_building(teams["red"] as Node, base_name,
				_building_name(base_name, red_lane, item, three_lanes), red_position, red_lane, "red")


func _place_building(team_node: Node, base_name: String, node_name: String,
		position: Vector2, lane: String, team_dir: String) -> void:
	var scene: PackedScene = _building_scene(base_name)
	if scene == null:
		push_error("map_forge: no building scene for '%s'" % base_name)
		return
	# subtype/team come from the same table BuildingLogic uses, recorded here as
	# well, so the QA report can state what was placed without reading properties
	# off a Node-typed reference.
	var team_value := team_dir
	var subtype_value := lane
	if not base_name in BuildingLogic.TEAM_STRUCTURE_NAMES:
		if base_name in BuildingLogic.TEAM_OWNED_NAMES:
			subtype_value = BuildingLogic.NEUTRAL_SUBTYPE
		else:
			team_value = "neutral"
			subtype_value = BuildingLogic.NEUTRAL_SUBTYPE
	var building: Node = _add_building(team_node, scene, node_name, position, subtype_value, team_value)
	BuildingLogic.apply_building_meta(building, base_name, team_dir, lane)
	_buildings.append({
		"name": node_name, "base": base_name, "dir": team_dir,
		"lane": lane, "team": team_value, "subtype": subtype_value, "pos": position,
	})


# Castle and church are unique per team. Barracks and towers are per lane, named
# the way the shipping maps name them: `_2` guards the own-base gate, `_1` is the
# forward tower a lane reaches before the enemy's. A one-lane map has nothing to
# disambiguate but the tower index, so it keeps that.
static func _building_name(base_name: String, lane: String, item: Dictionary, three_lanes: bool) -> String:
	match base_name:
		"castle", "church":
			return base_name
		"barrack":
			if three_lanes:
				return "barrack_%s" % lane
			return base_name
		"tower":
			var index := str(item.get("index", 1))
			if three_lanes:
				return "tower_%s_%s" % [lane, index]
			return "tower_%s" % index
	return base_name


static func mirrored_lane_name(lane: String) -> String:
	match lane:
		"top":
			return "bot"
		"bot":
			return "top"
	return lane


static func _building_scene(base_name: String) -> PackedScene:
	match base_name:
		"castle":
			return CASTLE_SCENE
		"barrack":
			return BARRACK_SCENE
		"tower":
			return TOWER_SCENE
		"blacksmith":
			return BLACKSMITH_SCENE
		"camp":
			return CAMP_SCENE
		"church":
			return CHURCH_SCENE
		"lumbermill":
			return LUMBERMILL_SCENE
		"mine":
			return MINE_SCENE
		"outpost":
			return OUTPOST_SCENE
	return null


# Towers and the barracks sit BESIDE their lane, at a distance along the lane and
# an offset across it, because a building blocks its own 64px cell (Navigation
# refuses it and Collisions creates a block for it) — a building standing in the
# lane makes units walk around their own road.
func _building_position(item: Dictionary, lane: String) -> Vector2:
	if item.has("t"):
		var polyline := _lane_polyline(lane)
		if polyline.size() >= 2:
			return LevelLayout.offset_along(polyline, float(item["t"]), float(item.get("offset", 0.0)))
	return item["pos"] as Vector2


func _lane_polyline(lane_name: String) -> PackedVector2Array:
	for entry in Array(_spec["lanes"]):
		var lane_spec: Dictionary = entry
		if str(lane_spec["name"]) == lane_name:
			return lane_spec["points"] as PackedVector2Array
	return PackedVector2Array()


# ---------------------------------------------------------------------------
# Geometry prepared before the scaffold builds anything
# ---------------------------------------------------------------------------

func _prepare_geometry() -> void:
	var size: Vector2 = _spec["size"] as Vector2
	_lanes = []
	_trails = []
	for entry in Array(_spec["lanes"]):
		var lane_spec: Dictionary = entry
		_lanes.append(lane_spec["points"] as PackedVector2Array)
	for entry in Array(_spec.get("trails", [])):
		var trail: PackedVector2Array = entry as PackedVector2Array
		_trails.append(trail)
		_trails.append(LevelLayout.rotate_polyline(trail, size))
	_river = LevelLayout.river_polyline(_spec["river_half"] as PackedVector2Array, size)
	var raw: Array = []
	for polyline in _lanes:
		raw.append_array(LevelLayout.polyline_intersections(polyline as PackedVector2Array, _river))
	_crossings = LevelLayout.dedupe_points(raw, 32.0)


func _lane_polyline_list() -> Array:
	var out: Array = []
	out.append_array(_lanes)
	return out


# ---------------------------------------------------------------------------
# Negative space: what may NOT be painted, and what each layer paints instead
# ---------------------------------------------------------------------------
# The layout is authored as protection sets rather than as per-layer regions,
# because "jungle covers everything except the road" and "road covers everything
# except the jungle" describe the same level only if the carve-outs are the primary
# data. Ground fills the whole region; everything else is subtracted from it.
func _level_sets() -> Dictionary:
	var size: Vector2 = _spec["size"] as Vector2
	var cell := LevelLayout.GROUND_CELL
	var region := Rect2(Vector2.ONE * float(-GROUND_MARGIN), size + Vector2.ONE * float(GROUND_MARGIN * 2))
	var river_half_width: float = float(_spec["river_width"]) / 2.0

	var ground := _closed(LevelLayout.to_set(LevelLayout.rect_cells(region, cell)), cell)
	var lane := _closed(LevelLayout.ribbon_cells(_lane_polyline_list(), LANE_HALF, cell), cell)
	var trail := _closed(LevelLayout.ribbon_cells(_trails, TRAIL_HALF, cell), cell)
	var river := _closed(LevelLayout.ribbon_cells([_river], river_half_width, cell), cell)
	var bank := _closed(LevelLayout.subtract_sets(
			LevelLayout.ribbon_cells([_river], river_half_width + RIVER_BANK_DEPTH, cell),
			[LevelLayout.ribbon_cells([_river], river_half_width, cell)]), cell)
	var plaza := _closed(LevelLayout.blob_cells(Array(_spec["plazas"]), cell, size), cell)
	var field := LevelLayout.blob_cells(Array(_spec["fields"]), cell, size)
	var jungle := LevelLayout.blob_cells(Array(_spec["jungle"]), cell, size)
	var border := _closed(LevelLayout.border_band(region, BORDER_DEPTH, cell, 0.45), cell)

	var compound_sets: Array = []
	for entry in Array(_spec["base_rects"]):
		var rect: Rect2 = entry as Rect2
		compound_sets.append(LevelLayout.to_set(LevelLayout.rect_cells(rect, cell)))
		compound_sets.append(LevelLayout.to_set(LevelLayout.rect_cells(LevelLayout.rotate_rect(rect, size), cell)))
	var compound := _closed(LevelLayout.union_sets(compound_sets), cell)

	# A bridge is a HOLE in the Water layer with paving under it: the paved strip is
	# "the lane corridor AND the disc around a crossing", and Water paints the river
	# minus that strip. Water is painted last of the ground layers, so the strip
	# shows through and no deck/bookkeeping has to be tracked anywhere else.
	var deck := _closed(LevelLayout.intersect_sets(lane,
			LevelLayout.disc_cells(_crossings, DECK_REACH, cell)), cell)
	var open_water := LevelLayout.subtract_sets(river, [deck])
	# A base is a walled yard, not a paved slab: the paving is a ring just inside
	# the wall (which is where the shipping maps put their walls — lining the edge of
	# a compound, not floating in the field), the pad each building stands on, and
	# the grass parade ground in between. Paving the whole compound is what made the
	# first draft's two halves read as one continuous floor.
	#
	# Both are closed under the tile mirror before they are used: a disc sampled onto
	# a grid is NOT its own mirror twin, because the grid's mirror axis sits half a
	# cell off the map centre, so an unclosed pad is exactly the kind of one-cell
	# asymmetry the symmetry report exists to catch.
	var pads := _closed(LevelLayout.union_sets(_building_pads(cell)), cell)
	var aprons := _closed(_base_aprons(cell), cell)
	var road_paved := LevelLayout.subtract_sets(LevelLayout.union_sets([lane, plaza, deck]), [open_water])
	var base_paved := LevelLayout.subtract_sets(LevelLayout.union_sets([pads, aprons]), [open_water, road_paved])

	# Trees are decided here, with the rest of the layout, and not during painting,
	# because the ground's darkest texture is the floor UNDER a canopy: the shipping
	# maps paint Grass Dark where their trees are (30% of that map against 36%
	# ordinary Grass) and ordinary Grass in the clearings inside a tree mass. Tie the
	# dark texture to the trees and the thinning noise that carves the clearings
	# carves grass at the same time, which is a look a grove-shaped region by itself
	# cannot produce.
	var trees := _tree_cells(LevelLayout.TREE_CELL, region)
	var canopy := _closed(_canopy_cells(trees, cell), cell)

	var paved := _brick_mix(road_paved, base_paved)
	var paved_cells := LevelLayout.union_sets([road_paved, base_paved])
	var mud := LevelLayout.union_sets([bank, trail,
			_closed(_above(LevelLayout.union_sets([jungle, field]), MUD_PATCH_NOISE, 40, cell), cell)])
	# A grove's shadow, but not a solid slab: the shipping maps sit 36% plain grass
	# against 30% grass_dark, so the canopy is thinned by patch noise (pair-stable, so
	# both halves thin identically) and plain grass comes back between the crowns.
	var grass_dark := _closed(_below(LevelLayout.union_sets([canopy, border]), CANOPY_SPECKLE, 48, cell), cell)
	var grass := LevelLayout.subtract_sets(ground, [paved_cells, mud, grass_dark, open_water])

	return {
		"region": region,
		"cell": cell,
		"ground": ground,
		"grass": grass,
		"grass_dark": grass_dark,
		"mud": mud,
		"paved": paved,
		"water": open_water,
		"lane": lane,
		"trail": trail,
		"plaza": plaza,
		"river": river,
		"bank": bank,
		"jungle": jungle,
		"border": border,
		"compound": compound,
		"deck": deck,
		"trees": trees,
	}


# A set is "closed" when a cell is in it exactly when the cell's mirrored twin is in
# it — TileBrush.mirrored_cell, the same mirror the editors' mirror-paint tool uses.
# Closing the regions is what makes the painted map read the same from either end:
# unions, differences and intersections of closed sets are closed, so there is one
# place to enforce it and no per-layer bookkeeping. Levels built from polylines
# (lanes, trails, river) are symmetric about the map centre by construction, but the
# tile grid's mirror axis sits half a cell off centre, so a ribbon sampled onto the
# grid is NOT closed by itself and shows up as decoration that is one tile wider on
# one side.
func _closed(cells: Dictionary, cell: int) -> Dictionary:
	var size: Vector2 = _spec["size"] as Vector2
	var out := cells.duplicate()
	for entry in cells:
		out[LevelLayout.mirrored(entry as Vector2i, cell, size)] = true
	return out


# Where trees go: grove blobs and the map rim, minus everything a tree would
# obstruct (the road and its shoulders, trails, bridgehead plazas, camp clearings,
# the river and its banks, a building's footprint, a wall span), then thinned by
# patch noise so a forest has clearings instead of a solid block.
func _tree_cells(cell: int, region: Rect2) -> Dictionary:
	var size: Vector2 = _spec["size"] as Vector2
	var keep := LevelLayout.union_sets([
		LevelLayout.blob_cells(Array(_spec["jungle"]), cell, size),
		LevelLayout.border_band(region, TREE_BORDER_DEPTH, cell, 0.55),
	])
	keep = LevelLayout.subtract_sets(keep, [
		_closed(LevelLayout.ribbon_cells(_lane_polyline_list(), TREE_LANE_CLEAR, cell), cell),
		_closed(LevelLayout.ribbon_cells(_trails, TRAIL_HALF + 16.0, cell), cell),
		_closed(_clearance_blobs(cell), cell),
		_closed(LevelLayout.ribbon_cells([_river], float(_spec["river_width"]) / 2.0 + RIVER_BANK_DEPTH + 16.0, cell), cell),
		_closed(_building_footprints(cell), cell),
		_closed(_wall_spans(cell), cell),
	])
	return _closed(_below(keep, TREE_CLEARING_NOISE, cell, cell), cell)


# Blobs that clear trees out. Only `plazas` are paved — a bridgehead is genuinely
# paved, while a neutral camp sits in a grass clearing, which is how the shipping
# maps place their camps. `fields` are open ground the same way.
func _clearance_blobs(cell: int) -> Dictionary:
	var size: Vector2 = _spec["size"] as Vector2
	return LevelLayout.union_sets([
		LevelLayout.blob_cells(Array(_spec["plazas"]), cell, size),
		LevelLayout.blob_cells(Array(_spec["fields"]), cell, size),
		LevelLayout.blob_cells(Array(_spec.get("clearings", [])), cell, size),
	])


# The floor a tree stands on: one 24px tree cell covers nine 8px ground cells, and
# those are the cells the shipping maps paint with their darkest grass.
static func _canopy_cells(trees: Dictionary, cell: int) -> Dictionary:
	var out := {}
	var step: int = LevelLayout.TREE_CELL / cell
	for entry in trees:
		var origin: Vector2i = (entry as Vector2i) * step
		for dy in range(step):
			for dx in range(step):
				out[origin + Vector2i(dx, dy)] = true
	return out


# The paved ring just inside a base's wall. The wall ring itself is generated from
# `base_rects`, so the paving comes from the same rects: a band BASE_BAND thick
# (just over two gameplay cells) along the inside of the perimeter, which leaves an
# open grass courtyard in the middle instead of paving the whole compound.
func _base_aprons(cell: int) -> Dictionary:
	var sets: Array = []
	for entry in Array(_spec["base_rects"]):
		sets.append(LevelLayout.border_band(entry as Rect2, BASE_BAND, cell, 0.35))
	return LevelLayout.union_sets(sets)


# Paving follows the buildings: a disc under each one, which merges into a paved
# courtyard where a base's buildings stand close together and stays a pad where they
# do not.
func _building_pads(cell: int) -> Array:
	var out: Array = []
	for record in _buildings:
		out.append(LevelLayout.disc_cells([record["pos"] as Vector2], BUILDING_PAD, cell))
	return out


# The paved cells split three ways. The shipping maps' roads measure a mix of the
# three brick textures in roughly 9.8 : 7.9 : 5.0 proportions (measured off their
# own rendered tiles), so the split is by hash-of-patch rather than by a fixed
# texture: paving that alternates per cell reads as a generated grid, paving that
# comes in 32px patches of three kinds reads as a road someone laid.
func _brick_mix(road_paved: Dictionary, base_paved: Dictionary) -> Dictionary:
	var out := {}
	var kinds := PAVED_LAYERS.size()
	var cell := LevelLayout.GROUND_CELL
	var size: Vector2 = _spec["size"] as Vector2
	for entry in road_paved:
		var cell_pos := entry as Vector2i
		# patch_pair, not patch: which brick a cell is painted with has to be a decision
		# the cell and its mirrored twin agree on, or a cell and its twin end up in
		# different brick layers and the paving is subtly different on each side.
		var pick := clampi(int(LevelLayout.patch_pair(cell_pos, cell, size, NOISE_ROAD) * float(kinds)), 0, kinds - 1)
		out[cell_pos] = str(PAVED_LAYERS[pick])
	for entry in base_paved:
		var cell_pos := entry as Vector2i
		if out.has(cell_pos):
			continue
		var pick := clampi(int(LevelLayout.patch_pair(cell_pos, cell, size, NOISE_COMPOUND) * float(kinds)), 0, kinds - 1)
		out[cell_pos] = str(PAVED_LAYERS[pick])
	return out


# The ground layers, in the scaffold's own draw order, each painted with the one
# source that layer is actually painted with in the shipping maps.
func _paint_ground(sets: Dictionary) -> void:
	_layer_stats.append(_paint_layer("Ground", sets["ground"]))
	_layer_stats.append(_paint_layer("Grass", sets["grass"]))
	_layer_stats.append(_paint_layer("Grass Dark", sets["grass_dark"]))
	_layer_stats.append(_paint_layer("Mud", sets["mud"]))
	var paved: Dictionary = sets["paved"]
	for layer_name in PAVED_LAYERS:
		var bucket := {}
		for entry in paved:
			if str(paved[entry]) == layer_name:
				bucket[entry as Vector2i] = true
		_layer_stats.append(_paint_layer(layer_name, bucket))


func _paint_water(sets: Dictionary) -> void:
	_layer_stats.append(_paint_layer("Water", sets["water"]))


func _paint_layer(layer_name: String, cells: Dictionary) -> Dictionary:
	var stats := {"layer": layer_name, "wanted": cells.size(), "painted": 0,
			"exact": 0, "orth": 0, "fill": 0, "none": 0, "source": -1, "sources": {}}
	var layer: TileMapLayer = _layers.get(layer_name) as TileMapLayer
	if layer == null or cells.is_empty():
		return stats
	# Read off the maps, not off a name: the shipping ground TileSet names only some
	# of its sources, so `dominant_source_id` is the answer that needs no agreement
	# between a layer name and a tile-source name. Repo rule (DECISIONS.md D20): a
	# ground layer paints only its own source, so every cell here takes one source.
	var source_id := TileRules.dominant_source_id(_rules, layer_name)
	stats["source"] = source_id
	if source_id < 0:
		stats["none"] = int(stats["none"]) + cells.size()
		return stats
	for entry in _sorted(cells):
		var cell := entry as Vector2i
		var picked: Dictionary = TileRules.pick(_rules, layer_name, source_id, cell, cells, _rng)
		var tier := str(picked["tier"])
		stats[tier] = int(stats[tier]) + 1
		if not bool(picked["found"]):
			continue
		layer.set_cell(cell, source_id, picked["atlas"] as Vector2i, 0)
		stats["painted"] = int(stats["painted"]) + 1
		var sources: Dictionary = stats["sources"]
		sources[source_id] = int(sources.get(source_id, 0)) + 1
	return stats


# The Trees layer is the one layer that cannot be painted from a name or a single
# source: its TileSet is eighteen single-tile species sources, and the shipping maps
# mix them. So the source is chosen per cell from the learned usage weights, seeded
# by a 48px hash patch (a grove is one species, its neighbours another, which is how
# a forest looks) and the tile within that species is still mask-picked, so grove
# interiors get the cluster sprites and grove edges get the singles.
func _paint_trees(sets: Dictionary) -> Dictionary:
	var stats := {"layer": "Trees", "wanted": 0, "painted": 0, "exact": 0, "orth": 0,
			"fill": 0, "none": 0, "source": -1, "sources": {}}
	var layer: TileMapLayer = _layers.get("Trees") as TileMapLayer
	if layer == null:
		return stats
	var cell := LevelLayout.TREE_CELL
	var size: Vector2 = _spec["size"] as Vector2
	# Decided by the layout, not here. The ground's darkest texture is derived from
	# this same set (see _tree_cells), so a forest and the floor it stands on cannot
	# end up disagreeing with each other.
	var keep: Dictionary = sets["trees"]
	stats["wanted"] = keep.size()
	var weights: Array = TileRules.source_weights(_rules, "Trees")
	for entry in _sorted(keep):
		var coords := entry as Vector2i
		var source_id := _grove_source(weights, LevelLayout.patch_pair(coords, cell, size, GROVE_BLOCK))
		if source_id < 0:
			continue
		var picked: Dictionary = TileRules.pick(_rules, "Trees", source_id, coords, keep, _rng)
		var tier := str(picked["tier"])
		stats[tier] = int(stats[tier]) + 1
		if not bool(picked["found"]):
			continue
		layer.set_cell(coords, source_id, picked["atlas"] as Vector2i, 0)
		stats["painted"] = int(stats["painted"]) + 1
		var sources: Dictionary = stats["sources"]
		sources[source_id] = int(sources.get(source_id, 0)) + 1
	return stats


static func _grove_source(weights: Array, value: float) -> int:
	if weights.is_empty():
		return -1
	# A grove is mostly ONE species. The shipping maps paint their entire Trees layer
	# with a single cluster sprite, which is what makes a forest read as a forest;
	# a learned mix applied to every block gives scattered bushes on a flat floor
	# instead. So the dominant species takes the first three quarters of a grove
	# block and the rest of the learned mix only shows up in the remainder.
	if value < GROVE_DOMINANT:
		return int(weights[0]["source_id"])
	var total := 0.0
	for entry in weights:
		total += float(entry["total"])
	if total <= 0.0:
		return int(weights[0]["source_id"])
	var want := clampf((value - GROVE_DOMINANT) / (1.0 - GROVE_DOMINANT), 0.0, 0.999999) * total
	var walked := 0.0
	for entry in weights:
		walked += float(entry["total"])
		if want < walked:
			return int(entry["source_id"])
	return int(weights[weights.size() - 1]["source_id"])


# ---------------------------------------------------------------------------
# Walls, and the lanes that cut through them
# ---------------------------------------------------------------------------
# A Walls cell is a gameplay span: navigation.gd turns every painted cell into a
# Collisions block and marks it unwalkable, and a cell whose team source is 1 is
# attributed to red. So walls mirror by SPAN rotation (LevelLayout.rotate_cell), the
# same mirroring rotate_point gives their positions — a base ring and its buildings
# have to end up in the same mirrored squares or red would stand outside its own
# wall. Painted decoration uses TileBrush.mirrored_cell instead, which is the grid
# convention the editors' mirror tool applies.
func _build_wall_plan() -> void:
	_wall_cells = {}
	var size: Vector2 = _spec["size"] as Vector2
	var grid := LevelLayout.grid_cells(size, LevelLayout.TILE)
	for entry in Array(_spec["base_rects"]):
		var rect: Rect2 = entry as Rect2
		for cell in LevelLayout.rect_border(rect, LevelLayout.TILE):
			_wall_cells[cell] = 0
		for cell in LevelLayout.rect_border(LevelLayout.rotate_rect(rect, size), LevelLayout.TILE):
			_wall_cells[cell] = 1
	for entry in Array(_spec["wall_segments"]):
		var segment: Dictionary = entry
		var source := 0 if str(segment["side"]) == "blue" else 1
		for cell in LevelLayout.segment_cells(segment["from"] as Vector2i, segment["to"] as Vector2i):
			_wall_cells[cell] = source
			_wall_cells[LevelLayout.rotate_cell(cell, grid)] = 1 - source
	_carve_walls()


# A lane that runs through a wall becomes a gate, and the gate needs no authoring:
# carving the wall wherever a lane centreline passes produces a two-cell opening
# exactly where the lane crosses, and the authored stubs beside it become the funnel.
func _carve_walls() -> void:
	var cut: Array = []
	for entry in _wall_cells.keys():
		var cell := entry as Vector2i
		var center := Vector2(cell) * float(LevelLayout.TILE) + Vector2.ONE * float(LevelLayout.TILE / 2)
		if LevelLayout.dist_to_polylines(center, _lane_polyline_list()) <= WALL_LANE_CLEAR:
			cut.append(entry)
			continue
		if LevelLayout.dist_to_polylines(center, _trails) <= WALL_LANE_CLEAR:
			cut.append(entry)
			continue
		if _inside_clearance(center):
			cut.append(entry)
			continue
		for record in _buildings:
			if center.distance_to(record["pos"] as Vector2) <= WALL_BUILDING_CLEAR:
				cut.append(entry)
				break
	for entry in cut:
		_wall_cells.erase(entry)


# Paved plazas and camp clearings both keep walls out: a wall through a bridgehead
# blocks the crossing it is supposed to guard, and a wall through a camp clearing
# puts a block inside the clearing.
func _inside_clearance(point: Vector2) -> bool:
	for entry in Array(_spec["plazas"]):
		if LevelLayout.inside_blob(point, entry as Dictionary):
			return true
	for entry in Array(_spec.get("clearings", [])):
		if LevelLayout.inside_blob(point, entry as Dictionary):
			return true
	return false


func _paint_walls() -> void:
	var stats := {"layer": "Walls", "wanted": _wall_cells.size(), "painted": 0,
			"exact": 0, "orth": 0, "fill": 0, "none": 0, "source": -1, "sources": {}}
	var layer: TileMapLayer = _layers.get("Walls") as TileMapLayer
	if layer == null:
		_layer_stats.append(stats)
		return
	var occupied := {}
	for entry in _wall_cells:
		occupied[entry] = true
	for entry in _sorted(_wall_cells):
		var cell := entry as Vector2i
		var source_id := int(_wall_cells[entry])
		var picked: Dictionary = TileRules.pick(_rules, "Walls", source_id, cell, occupied, _rng)
		var tier := str(picked["tier"])
		stats[tier] = int(stats[tier]) + 1
		if not bool(picked["found"]):
			continue
		layer.set_cell(cell, source_id, picked["atlas"] as Vector2i, 0)
		stats["painted"] = int(stats["painted"]) + 1
		var sources: Dictionary = stats["sources"]
		sources[source_id] = int(sources.get(source_id, 0)) + 1
	_wall_cells = occupied
	_layer_stats.append(stats)


# ---------------------------------------------------------------------------
# Props and the closest_tree markers a lumbermill/blacksmith needs
# ---------------------------------------------------------------------------

# one_lane_map.tscn has a waterfall AnimatedSprite2D in its props group. The frames
# are duplicated (not reparented) so the forged scene owns its own copy of the
# resource and the save does not reach sideways into another scene file; the sprite
# then goes at both ends of the river, where the water leaves the level.
func _add_props(map: Node) -> void:
	if not _allow_props:
		return
	var props := Node2D.new()
	props.name = "props"
	props.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	map.add_child(props)
	var source: Node = SOURCE_MAP.instantiate()
	var waterfall := source.get_node_or_null("props/waterfall") as AnimatedSprite2D
	if waterfall != null and waterfall.sprite_frames != null:
		var frames: SpriteFrames = waterfall.sprite_frames.duplicate(true) as SpriteFrames
		var size: Vector2 = _spec["size"] as Vector2
		var north := _river_edge(_river, 0.0)
		var south := _river_edge(_river, size.y)
		_place_waterfall(props, frames, waterfall, north, false)
		_place_waterfall(props, frames, waterfall, south, true)
	source.free()


func _place_waterfall(props: Node, frames: SpriteFrames, prototype: AnimatedSprite2D,
		position: Vector2, flipped: bool) -> void:
	if position == Vector2.INF or frames == null:
		return
	var sprite := AnimatedSprite2D.new()
	sprite.name = "waterfall_north" if not flipped else "waterfall_south"
	sprite.sprite_frames = frames
	sprite.animation = prototype.animation
	sprite.frame = prototype.frame
	sprite.offset = prototype.offset
	sprite.modulate = prototype.modulate
	sprite.flip_v = flipped
	sprite.position = position
	props.add_child(sprite)


# Where the river crosses a map edge, so the waterfall sits on the water and not on
# an arbitrary point of a wobbly polyline.
static func _river_edge(river: PackedVector2Array, edge_y: float) -> Vector2:
	for i in range(river.size() - 1):
		var a: Vector2 = river[i]
		var b: Vector2 = river[i + 1]
		if (a.y - edge_y) * (b.y - edge_y) > 0.0:
			continue
		if absf(b.y - a.y) < 0.001:
			return a
		var t := (edge_y - a.y) / (b.y - a.y)
		return a + (b - a) * clampf(t, 0.0, 1.0)
	return Vector2.INF


# map_manager warns when a blacksmith has no closest_tree, and spawns.gd's
# lumberjack_hire walks a lumberjack from the lumbermill to
# `lumbermill.closest_tree.global_position`. The scaffold invents a marker offset;
# the forge instead points at the nearest tree it actually painted, so the marker
# is a real tree on a real tile and a lumberjack has something to chop.
func _add_closest_tree_markers(map: Node) -> void:
	var layer: TileMapLayer = _layers.get("Trees") as TileMapLayer
	if layer == null:
		return
	var cells: Array = layer.get_used_cells()
	if cells.is_empty():
		return
	var step := float(LevelLayout.TREE_CELL)
	for record in _buildings:
		var base_name := str(record["base"])
		if base_name != "blacksmith" and base_name != "lumbermill":
			continue
		var position: Vector2 = record["pos"] as Vector2
		var best: Vector2i = cells[0] as Vector2i
		var best_distance := INF
		for entry in cells:
			var coords := entry as Vector2i
			var here := Vector2(coords) * step + Vector2.ONE * (step / 2.0)
			if here.distance_to(position) < best_distance:
				best_distance = here.distance_to(position)
				best = coords
		var building := map.get_node_or_null("buildings/%s/%s" % [record["dir"], record["name"]])
		if building == null:
			continue
		var marker := Marker2D.new()
		marker.name = "closest_tree"
		marker.position = (Vector2(best) * step + Vector2.ONE * (step / 2.0)) - position
		building.add_child(marker)


# ---------------------------------------------------------------------------
# QA: read the saved map back and report on the level, not on the build
# ---------------------------------------------------------------------------

func verify(path: String) -> Dictionary:
	var report := {"path": path, "ok": true, "problems": [], "lanes": [], "layers": _layer_stats,
			"buildings": _buildings, "crossings": _crossings, "symmetry": [],
			"blocked_cells": 0, "signature": ""}
	var packed: PackedScene = load(path) as PackedScene
	if packed == null:
		report["ok"] = false
		report["problems"].append({"level": "error", "message": "the saved scene could not be loaded"})
		_print_report(report)
		return report
	var map: Node = packed.instantiate()
	var base_map := map as BaseMap
	var size: Vector2 = base_map.size if base_map != null else _spec["size"] as Vector2

	for problem in MapValidator.new().validate(map):
		report["problems"].append(problem)
		if str(problem["level"]) == "error":
			report["ok"] = false

	var blocked := _blocked_cells(map)
	report["lanes"] = _lane_report(map, blocked)
	report["layers"] = _layer_stats
	report["symmetry"] = _symmetry_report(map)
	report["signature"] = _signature(map)
	report["blocked_cells"] = blocked.size()
	map.free()
	_print_report(report)
	return report


# Everything units cannot walk through: painted Walls cells (navigation.gd marks
# each one unwalkable) and the 64px cell a building occupies.
func _blocked_cells(map: Node) -> Dictionary:
	var blocked := {}
	var walls: TileMapLayer = map.get_node_or_null("tiles/walls/Walls") as TileMapLayer
	if walls != null:
		for entry in walls.get_used_cells():
			blocked[entry as Vector2i] = "wall"
	for record in _buildings:
		var cell := Vector2i(((record["pos"] as Vector2) / BUILDING_CELL).floor())
		if not blocked.has(cell):
			blocked[cell] = str(record["name"])
	return blocked


# Per lane: how long it is, whether its own spawn cell can actually reach the far
# spawn cell without crossing a wall or a building, and the narrowest free corridor
# measured across it. A lane that is blocked at its gate, or pinched to one cell
# wide, is a map that does not play.
func _lane_report(map: Node, blocked: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var grid := LevelLayout.grid_cells(_spec["size"] as Vector2, LevelLayout.TILE)
	for entry in Array(_spec["lanes"]):
		var lane_spec: Dictionary = entry
		var points: PackedVector2Array = lane_spec["points"] as PackedVector2Array
		var name := str(lane_spec["name"])
		var length := 0.0
		var narrowest := INF
		var narrowest_at := Vector2.INF
		for i in range(points.size() - 1):
			var a: Vector2 = points[i]
			var b: Vector2 = points[i + 1]
			length += a.distance_to(b)
			var steps := maxi(1, int(ceil(a.distance_to(b) / 24.0)))
			for s in range(steps + 1):
				var here: Vector2 = a.lerp(b, float(s) / float(steps))
				var dir := (b - a).normalized()
				var normal := Vector2(-dir.y, dir.x)
				var run := 0
				var widest := 0
				var offset := -LANE_HALF
				while offset <= LANE_HALF + 0.001:
					var probe := here + normal * offset
					var probe_cell := Vector2i((probe / BUILDING_CELL).floor())
					if blocked.has(probe_cell) or probe_cell.x < 0 or probe_cell.y < 0 \
							or probe_cell.x >= grid.x or probe_cell.y >= grid.y:
						run = 0
					else:
						run += 16
						widest = maxi(widest, run)
					offset += 16.0
				if widest < narrowest:
					narrowest = float(widest)
					narrowest_at = here
		var from_cell := Vector2i((points[0] / BUILDING_CELL).floor())
		var to_cell := Vector2i((points[points.size() - 1] / BUILDING_CELL).floor())
		out.append({
			"lane": name,
			"length": length,
			"reachable": _reachable(from_cell, to_cell, blocked, grid),
			"from_blocked": str(blocked.get(from_cell, "")),
			"to_blocked": str(blocked.get(to_cell, "")),
			"narrowest": narrowest,
			"narrowest_at": narrowest_at,
		})
	return out


static func _reachable(from_cell: Vector2i, to_cell: Vector2i, blocked: Dictionary, grid: Vector2i) -> bool:
	if blocked.has(to_cell):
		return false
	var visited := {from_cell: true}
	var queue: Array[Vector2i] = [from_cell]
	var head := 0
	while head < queue.size():
		var cell: Vector2i = queue[head]
		head += 1
		if cell == to_cell:
			return true
		for step in NEIGHBOURS4:
			var next: Vector2i = cell + step
			if next.x < 0 or next.y < 0 or next.x >= grid.x or next.y >= grid.y:
				continue
			if visited.has(next) or blocked.has(next):
				continue
			visited[next] = true
			queue.append(next)
	return false


# Every painted cell of every layer has to have its 180-degree twin painted on the
# same layer with the same source id. Symmetry of the LEVEL is what fairness means
# here; symmetry of the exact atlas variant is not asserted, because TileRules.pick
# draws a variant from an equivalence pool by seeded rng, and two tiles that the
# shipping maps use interchangeably for the same mask are interchangeable here too.
func _symmetry_report(map: Node) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var size: Vector2 = _spec["size"] as Vector2
	for layer_name in _layer_names():
		var layer := _find_layer(map, layer_name)
		if layer == null or layer.tile_set == null:
			continue
		var cells: Array = layer.get_used_cells()
		if layer_name == "Walls":
			# A Walls cell is a gameplay span AND a team attribution, so it mirrors by
			# span rotation — the same rotation rotate_point gives the buildings inside
			# the ring — and its twin must belong to the OPPOSITE team (blue wall 0
			# pairs with red wall 1). Applying the painted-decoration mirror here would
			# check the wrong axis and report a mismatch on every wall that is fine.
			var grid := LevelLayout.grid_cells(size, LevelLayout.TILE)
			var span_missing := 0
			var team_mismatch := 0
			for entry in cells:
				var cell := entry as Vector2i
				var twin_source := layer.get_cell_source_id(LevelLayout.rotate_cell(cell, grid))
				if twin_source < 0:
					span_missing += 1
				elif twin_source != 1 - layer.get_cell_source_id(cell):
					team_mismatch += 1
			out.append({"layer": layer_name, "cells": cells.size(), "mirror": "span",
					"unmirrored": span_missing, "source_mismatch": team_mismatch})
			continue
		var step := Vector2i(layer.tile_set.tile_size)
		var missing := 0
		var source_mismatch := 0
		for entry in cells:
			var cell := entry as Vector2i
			var twin := TileBrush.mirrored_cell(cell, step, size)
			if layer.get_cell_source_id(twin) < 0:
				missing += 1
			elif layer.get_cell_source_id(twin) != layer.get_cell_source_id(cell):
				source_mismatch += 1
		out.append({"layer": layer_name, "cells": cells.size(), "mirror": "tile",
				"unmirrored": missing, "source_mismatch": source_mismatch})
	return out


static func _layer_names() -> PackedStringArray:
	var names: PackedStringArray = PackedStringArray()
	for layer_name in GROUND_LAYERS:
		names.append(str(layer_name))
	names.append("Walls")
	names.append("Trees")
	return names


# A compact fingerprint of every painted cell (cell, source, atlas, alternative).
# Two forges of the same spec must agree on it, which is what a determinism test
# compares without keeping a megabyte of text in memory.
func _signature(map: Node) -> String:
	var parts: PackedStringArray = []
	for layer_name in _layer_names():
		var layer := _find_layer(map, layer_name)
		if layer == null:
			continue
		var cells: Array = layer.get_used_cells()
		cells.sort_custom(func(a, b): return (a as Vector2i).y < (b as Vector2i).y \
				or ((a as Vector2i).y == (b as Vector2i).y and (a as Vector2i).x < (b as Vector2i).x))
		var buffer := PackedInt32Array()
		for entry in cells:
			var cell := entry as Vector2i
			buffer.append(cell.x)
			buffer.append(cell.y)
			buffer.append(layer.get_cell_source_id(cell))
			buffer.append(layer.get_cell_atlas_coords(cell).x)
			buffer.append(layer.get_cell_atlas_coords(cell).y)
			buffer.append(layer.get_cell_alternative_tile(cell))
		var hash := 0
		for value in buffer:
			hash = hash * 31 + int(value)
			hash = hash & 0x7FFFFFFF
		parts.append("%s:%d:%d" % [layer_name, cells.size(), hash])
	return "|".join(parts)


func _print_report(report: Dictionary) -> void:
	print("")
	print("== FORGE: %s -> %s ==" % [str(_spec["name"]), str(report["path"])])
	print("-- problems ---------------------------------------------------------")
	var problems: Array = report["problems"]
	if problems.is_empty():
		print("  none (MapValidator found no errors and no warnings)")
	for problem in problems:
		print("  %-5s %s" % [str(problem["level"]), str(problem["message"])])
	print("-- lanes -------------------------------------------------------------")
	for lane in (report["lanes"] as Array):
		var entry: Dictionary = lane
		print("  %-4s length=%-7.0f reachable=%-5s gate=%s..%s narrowest_free=%-5.0fpx at %s" % [
				str(entry["lane"]), float(entry["length"]), str(entry["reachable"]),
				str(entry["from_blocked"]) if str(entry["from_blocked"]) != "" else "open",
				str(entry["to_blocked"]) if str(entry["to_blocked"]) != "" else "open",
				float(entry["narrowest"]), str(entry["narrowest_at"])])
	print("-- river crossings ---------------------------------------------------")
	print("  %s" % str(report["crossings"]))
	print("-- tile layers (cells painted, and how each tile was chosen) ---------")
	for stats in (report["layers"] as Array):
		var entry: Dictionary = stats
		var sources: Dictionary = entry["sources"]
		var keys: Array = sources.keys()
		keys.sort()
		var mixes: PackedStringArray = []
		for key in keys:
			mixes.append("src%s x%d" % [str(key), int(sources[key])])
		print("  %-12s src=%-3s wanted=%-6d painted=%-6d exact=%-6d orth=%-5d fill=%-4d none=%-4d %s" % [
				str(entry["layer"]), str(entry["source"]), int(entry["wanted"]), int(entry["painted"]),
				int(entry["exact"]), int(entry["orth"]), int(entry["fill"]), int(entry["none"]),
				", ".join(mixes)])
	print("-- symmetry (cells whose 180-degree twin is NOT painted on the same layer)")
	for entry in (report["symmetry"] as Array):
		print("  %-12s mirror=%-5s cells=%-6d unmirrored=%-4d %s=%d" % [
				str(entry["layer"]), str(entry["mirror"]), int(entry["cells"]), int(entry["unmirrored"]),
				"team_flip_mismatch" if str(entry["mirror"]) == "span" else "source_mismatch",
				int(entry["source_mismatch"])])
	print("-- buildings ---------------------------------------------------------")
	for record in (report["buildings"] as Array):
		var entry: Dictionary = record
		print("  buildings/%-5s %-14s team=%-7s subtype=%-8s at %s" % [
				str(entry["dir"]), str(entry["name"]), str(entry["team"]),
				str(entry["subtype"]), str(entry["pos"])])
	print("-- blocked 64px cells: %d   signature: %s" % [int(report["blocked_cells"]), str(report["signature"])])
	print("== %s ==" % ["OK" if bool(report["ok"]) else "PROBLEMS"])


# ---------------------------------------------------------------------------
# Small set helpers used by the layout above
# ---------------------------------------------------------------------------

# Cells whose patch noise is at or above / below a threshold: courtyards inside a
# paved base, grass_dark speckle inside a field, mud clearings inside a grove, and
# the thinning that gives a forest its gaps.
func _above(cells: Dictionary, threshold: float, block: int, step: int) -> Dictionary:
	var out := {}
	var size: Vector2 = _spec["size"] as Vector2
	for entry in cells:
		if LevelLayout.patch_pair(entry as Vector2i, step, size, block) >= threshold:
			out[entry] = true
	return out


func _below(cells: Dictionary, threshold: float, block: int, step: int) -> Dictionary:
	var out := {}
	var size: Vector2 = _spec["size"] as Vector2
	for entry in cells:
		if LevelLayout.patch_pair(entry as Vector2i, step, size, block) < threshold:
			out[entry] = true
	return out


# Cells are visited in a fixed order so the seeded rng draws the same variants every
# time the same map is forged. Dict iteration order is insertion order, and the
# insertion order of a union of sets depends on the order the sets were built,
# which is stable but far less obvious than sorting — and an unobvious order is a
# determinism bug waiting to be introduced by the next layout edit.
static func _sorted(cells: Dictionary) -> Array:
	var coords: Array = cells.keys()
	coords.sort_custom(func(a, b): return (a as Vector2i).y < (b as Vector2i).y \
			or ((a as Vector2i).y == (b as Vector2i).y and (a as Vector2i).x < (b as Vector2i).x))
	return coords


# The scaffold's layer paths are tiles/ground/<Layer>, tiles/walls/Walls and
# tiles/trees/Trees — the folder names are lower-case and the layer names are not,
# so every lookup in this file goes through here rather than assembling a path.
static func _layer_path(layer_name: String) -> String:
	match layer_name:
		"Walls":
			return "tiles/walls/Walls"
		"Trees":
			return "tiles/trees/Trees"
	return "tiles/ground/%s" % layer_name


static func _find_layer(map: Node, layer_name: String) -> TileMapLayer:
	return map.get_node_or_null(_layer_path(layer_name)) as TileMapLayer


func _collect_layers(map: Node) -> void:
	_layers = {}
	for layer_name in _layer_names():
		var layer := _find_layer(map, layer_name)
		if layer != null:
			_layers[layer_name] = layer


func _building_footprints(cell: int) -> Dictionary:
	var out := {}
	for record in _buildings:
		var position: Vector2 = record["pos"] as Vector2
		out = LevelLayout.union_sets([out, LevelLayout.disc_cells([position], TREE_BUILDING_CLEAR, cell)])
	return out


func _wall_spans(cell: int) -> Dictionary:
	var out: Dictionary = _wall_cells
	if cell == LevelLayout.TILE:
		return out
	var sets: Array = [out]
	for entry in out:
		var wall_cell := entry as Vector2i
		sets.append(LevelLayout.to_set(LevelLayout.rect_cells(
				Rect2(Vector2(wall_cell) * float(LevelLayout.TILE), Vector2.ONE * float(LevelLayout.TILE)), cell)))
	return LevelLayout.union_sets(sets)
