extends RefCounted

# =============================================================================
# Level layout (tools/map_forge/level_layout.gd) — the left-to-right maps
# =============================================================================
# The design half of the forge: what is on the map and where, expressed as plain
# data + geometry, with no Godot scene anywhere in it. map_forge.gd turns this
# into TileMapLayer cells, buildings and lanes; a test can read it directly.
#
# Both maps keep the shipping maps' 180-degree point symmetry (the rotation the
# editors mirror with). Every feature is authored ONCE, on the blue side, and the
# forge emits its rotation twin: `rotate_point` / `rotate_polyline` for buildings,
# lanes, trails and wall spans, and TileBrush.mirrored_cell for painted cells.
# Mirroring about the map centre maps blue's base onto red's base and maps blue's
# TOP lane onto red's BOT lane — which is how the shipping three-lane map names
# its buildings too (blue tower_top_1 at (158,412) pairs with red tower_bot_1 at
# (1948,1700) on a 2112x2112 map), so the red side is never authored twice and
# cannot drift. A MOBA map is fair when it survives being overlaid with itself
# rotated 180 degrees; building everything from one half is how this layout
# guarantees that instead of hoping it came out that way.
#
# MOBA layout rules applied here (sourcing in docs/MAP-DESIGN.md):
#   - three lanes of comparable length hugging the map edges, each with its own
#     jungle flank;
#   - a river across the middle that every lane must cross exactly once, so the
#     crossings are the chokepoints and the bridgeheads are the fight;
#   - the lane length is spent inside the base-to-base corridor, and the forward
#     tower stands at ~0.42 of the lane before the crossing;
#   - two towers per lane per team (own-gate tower + forward tower), barracks
#     behind the gate, castle in the base centre behind the barracks;
#   - neutral camps in jungle clearings off the lanes: safe pair near own base,
#     contested pair near the river, the biggest one river-side;
#   - jungle trails: narrow diagonals between lane pairs (a gank route with a
#     parallel fallback — the road is the fallback);
#   - paved corridors ~3.5 tiles wide, bridges as a gap in the water.
# =============================================================================

# Gameplay grid: Walls cells, building footprints, navigation, lane snapping.
const TILE := 64

# Lane names spawns.gd expects when a map has exactly three lanes.
const LANE_NAMES: PackedStringArray = ["top", "mid", "bot"]

# A corridor this wide reads as a lane: three 64px tiles across, which is what
# the shipping one-lane map's road measures (~224px of paving, measured off its
# rendered tiles).
const LANE_WIDTH := 224.0
const LANE_CORE_WIDTH := 128.0

# Painting grids: the shipping ground layers paint 8px cells (11x5 tiles of an
# 88x40 atlas strip), the Trees layer paints 24px cells (32x48 sprites, so a
# cluster overlaps its neighbours the way a real grove does).
const GROUND_CELL := 8
const TREE_CELL := 24

# The repo's own tile-mirror formula, preloaded under a name that cannot collide
# with the class the editor uses.
const TileBrush := preload("res://addons/map_editor/tile_brush_logic.gd")


# ---------------------------------------------------------------------------
# Geometry helpers (pure math, used by the forge and by tests)
# ---------------------------------------------------------------------------

static func rotate_point(point: Vector2, map_size: Vector2) -> Vector2:
	return map_size - point


# A blue-side polyline and its red-side twin. The twin is REVERSED: lanes are
# stored blue -> red (WalkLane.get_lane_path reverses them for the red team), so
# the 180-degree rotation of a blue -> red lane is a red -> blue lane, and
# reversing it gives the lane the blue team walks on the other side of the map.
static func rotate_polyline(points: PackedVector2Array, map_size: Vector2) -> PackedVector2Array:
	var rotated: PackedVector2Array = PackedVector2Array()
	for i in range(points.size() - 1, -1, -1):
		rotated.append(rotate_point(points[i], map_size))
	return rotated


# A rect and its rotation twin (both corners rotate, so the size is unchanged).
static func rotate_rect(rect: Rect2, map_size: Vector2) -> Rect2:
	return Rect2(map_size - rect.end, rect.size)


# A 64px wall cell and its geometric twin. Walls are gameplay spans (a cell
# blocks exactly its own 64px square), so they mirror by SPAN rotation, which is
# the same mirroring rotate_point gives their positions. TileBrush.mirrored_cell
# is the tile-grid convention used for PAINTED cells; the two differ by one cell
# at these grid sizes, and the shipping maps have the same property (their
# building positions were eyeballed against their own tile mirror).
static func rotate_cell(coords: Vector2i, cells: Vector2i) -> Vector2i:
	return Vector2i(cells.x - 1 - coords.x, cells.y - 1 - coords.y)


static func grid_cells(map_size: Vector2, cell: int) -> Vector2i:
	return Vector2i(int(map_size.x / cell), int(map_size.y / cell))


static func rect_cells(rect: Rect2, cell: int) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	var first := Vector2i((rect.position / cell).floor())
	var last := Vector2i(((rect.end - Vector2.ONE * 0.001) / cell).floor())
	for x in range(first.x, last.x + 1):
		for y in range(first.y, last.y + 1):
			cells.append(Vector2i(x, y))
	return cells


static func rect_border(rect: Rect2, cell: int) -> Array[Vector2i]:
	var first := Vector2i((rect.position / cell).floor())
	var last := Vector2i(((rect.end - Vector2.ONE * 0.001) / cell).floor())
	var border: Array[Vector2i] = []
	for coords in rect_cells(rect, cell):
		if coords.x == first.x or coords.y == first.y or coords.x == last.x or coords.y == last.y:
			border.append(coords)
	return border


# Every cell on the straight line between two cells, inclusive. Wall segments are
# authored this way because a wall is a run of cells, not a polyline.
static func segment_cells(from: Vector2i, to: Vector2i) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	var step := Vector2i(signi(to.x - from.x), signi(to.y - from.y))
	var count := maxi(absi(to.x - from.x), absi(to.y - from.y))
	for i in range(count + 1):
		cells.append(from + step * i)
	return cells


static func dist_to_polyline(point: Vector2, points: PackedVector2Array) -> float:
	var best := INF
	for i in range(points.size()):
		if i == 0:
			best = minf(best, point.distance_to(points[0]))
			continue
		best = minf(best, _dist_to_segment(point, points[i - 1], points[i]))
	return best


static func _dist_to_segment(point: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var length_sq := ab.length_squared()
	if length_sq <= 0.0001:
		return point.distance_to(a)
	var t := clampf((point - a).dot(ab) / length_sq, 0.0, 1.0)
	return point.distance_to(a + ab * t)


static func dist_to_polylines(point: Vector2, polylines: Array) -> float:
	var best := INF
	for polyline in polylines:
		best = minf(best, dist_to_polyline(point, polyline as PackedVector2Array))
	return best


# Where a lane crosses the river: the chokepoints the forge paves into bridges.
static func polyline_intersections(a: PackedVector2Array, b: PackedVector2Array) -> Array[Vector2]:
	var hits: Array[Vector2] = []
	for i in range(a.size() - 1):
		for j in range(b.size() - 1):
			var hit := _segment_intersection(a[i], a[i + 1], b[j], b[j + 1])
			if hit != Vector2.INF:
				hits.append(hit)
	return hits


static func _segment_intersection(p1: Vector2, p2: Vector2, p3: Vector2, p4: Vector2) -> Vector2:
	var d1 := p2 - p1
	var d2 := p4 - p3
	var denominator := d1.cross(d2)
	if absf(denominator) < 0.0001:
		return Vector2.INF
	var t := (p3 - p1).cross(d2) / denominator
	var u := (p3 - p1).cross(d1) / denominator
	if t < 0.0 or t > 1.0 or u < 0.0 or u > 1.0:
		return Vector2.INF
	return p1 + d1 * t


# Two polylines that meet head-on cross a shared endpoint twice; a lane crossing
# the river at a point that is also a lane point reports two hits, and the forge
# would then build two bridgeheads 1px apart. Collapse near-duplicates.
static func dedupe_points(points: Array, min_distance: float) -> Array[Vector2]:
	var kept: Array[Vector2] = []
	for point in points:
		var same := false
		for other in kept:
			if (other as Vector2).distance_to(point as Vector2) <= min_distance:
				same = true
				break
		if not same:
			kept.append(point as Vector2)
	return kept


# The river as one polyline from map edge to map edge: `river_half` is authored
# from the centre outward on one side, and the other half is its rotation. Join
# rotated-first then half (dropping the duplicated centre) so the polyline stays
# continuous; joining half-then-rotated would draw one water segment straight
# across the whole map.
static func river_polyline(half: PackedVector2Array, map_size: Vector2) -> PackedVector2Array:
	var rotated := rotate_polyline(half, map_size)
	var joined: PackedVector2Array = PackedVector2Array()
	for i in range(rotated.size() - 1):
		joined.append(rotated[i])
	for i in range(half.size()):
		joined.append(half[i])
	return joined


# A point `offset` pixels along the perpendicular of a polyline at `t`
# (0 = start, 1 = end). Used to sit towers and neutral camps BESIDE a lane
# instead of in it: a building blocks its own 64px cell (Navigation blocks it and
# Collisions creates a block for it), so a building in the lane corridor makes
# units walk around their own road.
static func offset_along(polyline: PackedVector2Array, t: float, offset: float) -> Vector2:
	var total := 0.0
	var segments: Array[float] = []
	for i in range(polyline.size() - 1):
		var length := polyline[i].distance_to(polyline[i + 1])
		segments.append(length)
		total += length
	if total <= 0.0 or polyline.size() < 2:
		return polyline[0]
	var want := clampf(t, 0.0, 1.0) * total
	var walked := 0.0
	for i in segments.size():
		if walked + segments[i] >= want or i == segments.size() - 1:
			var local_t := 1.0 if segments[i] <= 0.0001 else clampf((want - walked) / segments[i], 0.0, 1.0)
			var a: Vector2 = polyline[i]
			var b: Vector2 = polyline[i + 1]
			var dir := (b - a).normalized()
			var normal := Vector2(-dir.y, dir.x)
			return a.lerp(b, local_t) + normal * offset
		walked += segments[i]
	return polyline[polyline.size() - 1]


# A wobbled circle as {center, radius, phase, wobble} so a blob is a data value a
# test can check, and the forge turns it into cells the same way for every
# texture (so a forest floor, a forest and a paved plaza share a shape, which is
# what makes a grove read as standing on its own clearing).
static func blob(center: Vector2, radius: float, phase: float = 0.0, wobble: float = 0.16) -> Dictionary:
	return {"center": center, "radius": radius, "phase": phase, "wobble": wobble}


static func blobs(definition: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for entry in definition:
		out.append(entry as Dictionary)
	return out


static func inside_blob(point: Vector2, blob: Dictionary) -> bool:
	var offset := point - (blob["center"] as Vector2)
	var radius := float(blob["radius"])
	var wobble := float(blob["wobble"])
	var phase := float(blob["phase"])
	var theta := offset.angle()
	var limit := radius * (1.0 + wobble * sin(3.0 * theta + phase) \
			+ 0.6 * wobble * sin(5.0 * theta + phase * 1.7))
	return offset.length_squared() <= limit * limit


# A deterministic 0..1 value per `block`-sized patch, not per cell. Two reasons it
# is hash-of-patch instead of a RandomNumberGenerator draw: a cell's tile choice
# has to be stable when the same cell is asked about twice (the forge asks twice:
# once for the blue side, once when it checks its own output), and patch-sized
# noise is what turns a mask-picked texture into a PATCHY field, which is what
# the shipping maps look like. A per-cell draw gives salt-and-pepper instead.
static func patch(coords: Vector2i, block: int) -> float:
	var key := Vector2i(floori(float(coords.x) / float(block)), floori(float(coords.y) / float(block)))
	# A multiply-then-xorshift finalizer (splitmix-style), not just a multiply. A plain
	# linear combination of the two coordinates hashes into DIAGONAL BANDS, which shows
	# up in the painted map as paving that switches texture along a diagonal seam — the
	# xorshift rounds are what make the mix actually mixed.
	var hash: int = (key.x * 374761393 + key.y * 668265263) & 0x7FFFFFFF
	hash = ((hash ^ (hash >> 13)) * 1274126177) & 0x7FFFFFFF
	hash = hash ^ (hash >> 16)
	return float(hash & 0xFFFF) / 65536.0


# A noise value that a cell and its mirrored twin AGREE on. Noise decides which of the
# three brick textures a paved cell is painted with, which parts of a base compound are
# grass courtyards, which species a tree grove is, and where a field goes patchy — and
# if noise is per-cell, a cell and its 180-degree twin end up in different layers, which
# is precisely the small, invisible, one-sided asymmetry that makes a mirrored map
# unfair. Taking the value from the lower-numbered cell of the pair makes them agree.
static func patch_pair(coords: Vector2i, cell: int, map_size: Vector2, block: int) -> float:
	var twin := mirrored(coords, cell, map_size)
	var canonical := coords
	if twin.y < canonical.y or (twin.y == canonical.y and twin.x < canonical.x):
		canonical = twin
	return patch(canonical, block)


# ---------------------------------------------------------------------------
# Cell sets (Vector2i -> true dictionaries; the forge unions/subtracts them)
# ---------------------------------------------------------------------------

static func to_set(cells: Array) -> Dictionary:
	var set := {}
	for coords in cells:
		set[coords as Vector2i] = true
	return set


static func union_sets(sets: Array) -> Dictionary:
	var out := {}
	for set in sets:
		for coords in (set as Dictionary):
			out[coords] = true
	return out


# Both sets cover the cell — the bridge decks are "the lane corridor AND the
# disc around a crossing", i.e. the paved strip that carries a lane across the
# water, and the water is the river minus that strip (Water draws last, so a
# bridge is a HOLE in the Water layer with paving under it, which is exactly how
# the shipping maps' bridges read).
static func intersect_sets(a: Dictionary, b: Dictionary) -> Dictionary:
	var out := {}
	for coords in a:
		if b.has(coords):
			out[coords] = true
	return out


static func subtract_sets(base: Dictionary, cut: Array) -> Dictionary:
	var out := {}
	for coords in base:
		var blocked := false
		for set in cut:
			if (set as Dictionary).has(coords):
				blocked = true
				break
		if not blocked:
			out[coords] = true
	return out


# Painted-cell mirroring through the repo's own formula, so a forged map's
# coverage is closed under exactly the mirroring the editors' paint tool applies
# (TileBrush.paint_cells writes the twin of every painted cell).
static func mirrored(coords: Vector2i, cell: int, map_size: Vector2) -> Vector2i:
	return TileBrush.mirrored_cell(coords, Vector2i(cell, cell), map_size)


static func symmetrize(set: Dictionary, cell: int, map_size: Vector2) -> Dictionary:
	var out := {}
	for coords in set:
		out[coords] = true
		out[mirrored(coords as Vector2i, cell, map_size)] = true
	return out


# Blob cells, blue side authored + every cell's mirrored twin. Tested on the
# blob's own bounding box, so a 220px field costs a few thousand tests instead of
# a walk of the whole map.
static func blob_cells(blobs: Array, cell: int, map_size: Vector2) -> Dictionary:
	var set := {}
	for entry in blobs:
		var blob: Dictionary = entry
		var radius := float(blob["radius"])
		var pad := radius * (1.0 + 1.6 * float(blob["wobble"]))
		var center: Vector2 = blob["center"]
		var bbox := Rect2(center - Vector2.ONE * pad, Vector2.ONE * pad * 2.0)
		for coords in rect_cells(bbox, cell):
			if inside_blob(Vector2(coords) * float(cell) + Vector2.ONE * (float(cell) / 2.0), blob):
				set[coords] = true
				set[mirrored(coords, cell, map_size)] = true
	return set


# The cells within `half_width` of any polyline: lanes, trails, the river. Tested
# per SEGMENT bounding box, which is the corridor and nothing else.
static func ribbon_cells(polylines: Array, half_width: float, cell: int) -> Dictionary:
	var set := {}
	for entry in polylines:
		var polyline: PackedVector2Array = entry as PackedVector2Array
		for i in range(polyline.size() - 1):
			var a: Vector2 = polyline[i]
			var b: Vector2 = polyline[i + 1]
			var bbox := Rect2(Vector2(minf(a.x, b.x), minf(a.y, b.y)) - Vector2.ONE * half_width, \
					Vector2(absf(b.x - a.x), absf(b.y - a.y)) + Vector2.ONE * half_width * 2.0)
			bbox = Rect2(bbox.position, bbox.size + Vector2.ONE * half_width)
			for coords in rect_cells(bbox, cell):
				var center := Vector2(coords) * float(cell) + Vector2.ONE * (float(cell) / 2.0)
				if _dist_to_segment(center, a, b) <= half_width:
					set[coords] = true
	return set


# The cells within `reach` of any of the given points (a bridgehead, a camp yard).
static func disc_cells(centers: Array, reach: float, cell: int) -> Dictionary:
	var set := {}
	for entry in centers:
		var center: Vector2 = entry as Vector2
		var bbox := Rect2(center - Vector2.ONE * reach, Vector2.ONE * reach * 2.0)
		for coords in rect_cells(bbox, cell):
			var here := Vector2(coords) * float(cell) + Vector2.ONE * (float(cell) / 2.0)
			if here.distance_to(center) <= reach:
				set[coords] = true
	return set


# The band hugging the outer edge of a rect: the shipping maps' border is organic
# grass_dark + trees rather than a strict band, so the depth itself is wobbled by
# patch noise and the border gets an irregular inside edge.
static func border_band(rect: Rect2, depth: float, cell: int, wobble: float) -> Dictionary:
	var set := {}
	for coords in rect_cells(rect, cell):
		var here := Vector2(coords) * float(cell) + Vector2.ONE * (float(cell) / 2.0)
		var edge := minf(minf(here.x - rect.position.x, rect.end.x - here.x), \
				minf(here.y - rect.position.y, rect.end.y - here.y))
		if edge <= depth * (1.0 + wobble * (patch(coords, 48) - 0.5) * 2.0):
			set[coords] = true
	return set


# ---------------------------------------------------------------------------
# Map specs
# ---------------------------------------------------------------------------

static func specs() -> Array[Dictionary]:
	return [one_lane(), three_lane()]


static func by_name(name: String) -> Dictionary:
	for spec in specs():
		if String(spec["name"]) == name:
			return spec
	return {}


# The horizontal answer to one_lane_map.tscn: the same element inventory (a
# castle, a barrack and two towers per team, a blacksmith and a camp neutral per
# side, one lane), laid out blue-left / red-right instead of blue-below /
# red-above, with the river running north-south across the single lane.
static func one_lane() -> Dictionary:
	var size := Vector2(1536, 1024)
	var base := Rect2(64, 320, 320, 384)
	var mid_lane: PackedVector2Array = PackedVector2Array([
		Vector2(384, 512), Vector2(576, 464), Vector2(768, 512),
		Vector2(960, 560), Vector2(1152, 512),
	])
	var river_half: PackedVector2Array = PackedVector2Array([
		Vector2(768, 512), Vector2(736, 384), Vector2(792, 256),
		Vector2(744, 128), Vector2(768, -32),
	])
	var blue: Array[Dictionary] = [
		{"base": "castle", "lane": "mid", "pos": Vector2(160, 512)},
		{"base": "barrack", "lane": "mid", "pos": Vector2(288, 512)},
		# Two towers on the one lane: `_2` guards the own base gate, `_1` stands
		# at 0.42 of the lane before the crossing (the mid-lane T1 ratio the
		# shipping three-lane map's own tower spacing measures).
		{"base": "tower", "lane": "mid", "index": 2, "t": 0.10, "offset": -136.0},
		{"base": "tower", "lane": "mid", "index": 1, "t": 0.42, "offset": 136.0},
		# Neutrals in jungle clearings on opposite flanks of the lane, the way
		# one_lane_map puts its blacksmith and camp on opposite sides.
		{"base": "blacksmith", "neutral": true, "pos": Vector2(520, 768)},
		{"base": "camp", "neutral": true, "pos": Vector2(560, 256)},
	]
	return {
		"name": "left_right_one_lane_map",
		"seed": 1205,
		"size": size,
		"camera_limit": Vector2(768, 512),
		"zoom_limit": Vector2(0.56, 2.0),
		"neutrals": ["blacksmith", "camp"],
		"lanes": [{"name": "mid", "points": mid_lane}],
		"base_rects": [base],
		"river_half": river_half,
		"river_width": 56.0,
		"blue_buildings": blue,
		"jungle": blobs([
			blob(Vector2(470, 742), 168.0, 0.6),
			blob(Vector2(660, 660), 112.0, 4.0),
			blob(Vector2(300, 180), 132.0, 1.3),
			blob(Vector2(200, 872), 124.0, 2.9),
			blob(Vector2(700, 320), 116.0, 5.4),
			blob(Vector2(440, 120), 112.0, 3.5),
			blob(Vector2(560, 256), 124.0, 1.1),
			blob(Vector2(520, 768), 124.0, 3.7),
			blob(Vector2(680, 900), 108.0, 2.2),
			blob(Vector2(700, 140), 108.0, 4.8),
		]),
		# Clearings inside the groves (see the three-lane note): the camps already
		# have their own clearings in `clearings`.
		"fields": blobs([
			blob(Vector2(470, 742), 84.0, 0.9),
			blob(Vector2(470, 430), 92.0, 3.3),
			blob(Vector2(300, 180), 64.0, 1.8),
			blob(Vector2(680, 900), 72.0, 4.4),
		]),
		# Paved only at the bridgehead (its rotation twin is itself: the crossing IS
		# the map centre). A neutral camp gets a grass clearing, not a paved pad —
		# the shipping maps put their camps on grass, and paving every camp is what
		# turned the first draft's paving into amoebas.
		"plazas": blobs([
			blob(Vector2(768, 512), 96.0, 1.7, 0.08),
		]),
		"clearings": blobs([
			blob(Vector2(520, 768), 78.0, 0.4, 0.12),
			blob(Vector2(560, 256), 78.0, 2.6, 0.12),
		]),
		# Two jungle diagonals, one per flank: each leaves the road beside the
		# base gate, runs through the groves, and ramps back onto the road at the
		# bridgehead. The road is the parallel fallback.
		"trails": [
			PackedVector2Array([Vector2(452, 624), Vector2(560, 690), Vector2(690, 650), Vector2(760, 552)]),
			PackedVector2Array([Vector2(452, 372), Vector2(560, 330), Vector2(690, 372), Vector2(760, 470)]),
		],
		"wall_segments": _one_lane_walls(),
		"expect_lane_count": 1,
	}


# The horizontal battle map: three lanes, a river every lane must cross, two
# towers per lane per team, three barracks per base, a team church, and the same
# five neutrals per side the shipping three-lane map carries.
static func three_lane() -> Dictionary:
	var size := Vector2(2112, 1536)
	var base := Rect2(64, 448, 384, 640)
	# Lanes hug the map edges (the shipping three-lane map does the same for its
	# top/bot lanes), enter blue's base through its top/mid/bot gates and leave
	# through the enemy base's far gates. mid is its own rotation twin.
	var top_lane: PackedVector2Array = PackedVector2Array([
		Vector2(256, 448), Vector2(256, 256), Vector2(576, 160),
		Vector2(1056, 192), Vector2(1536, 160), Vector2(1856, 256), Vector2(1856, 448),
	])
	var mid_lane: PackedVector2Array = PackedVector2Array([
		Vector2(448, 768), Vector2(704, 736), Vector2(1056, 768),
		Vector2(1408, 736), Vector2(1664, 768),
	])
	var bot_lane := rotate_polyline(top_lane, size)
	var river_half: PackedVector2Array = PackedVector2Array([
		Vector2(1056, 768), Vector2(1024, 600), Vector2(1096, 440),
		Vector2(1040, 300), Vector2(1064, 160), Vector2(1040, -32),
	])

	# Blue-side buildings. The red side is the forge's rotation of these, so blue
	# TOP-lane buildings become red BOT-lane buildings, exactly as the shipping
	# three-lane map names them.
	var blue: Array[Dictionary] = [
		{"base": "castle", "lane": "mid", "pos": Vector2(160, 768)},
		{"base": "barrack", "lane": "top", "pos": Vector2(288, 544), "index": 1},
		# The mid barrack stands BESIDE its gate, not in the lane: a building blocks
		# its own 64px cell, and a barrack sitting on the lane centreline pinches the
		# gate to a single walkable cell.
		{"base": "barrack", "lane": "mid", "pos": Vector2(384, 640), "index": 1},
		{"base": "barrack", "lane": "bot", "pos": Vector2(224, 992), "index": 1},
		# Two towers per lane: `_2` guards the own-base gate, `_1` stands at 0.42
		# of the lane, short of the crossing. Naming follows the shipping maps
		# (blue tower_top_1 is the far one, tower_top_2 the near one), and the
		# offsets alternate sides so a lane keeps a clear flank on both halves.
		# 136px, not 104: a tower blocks the 64px cell its position falls in, and
		# 104px puts the edge of that cell inside the lane's own two-cell corridor.
		{"base": "tower", "lane": "mid", "index": 2, "t": 0.10, "offset": -136.0},
		{"base": "tower", "lane": "mid", "index": 1, "t": 0.42, "offset": 136.0},
		{"base": "tower", "lane": "top", "index": 2, "t": 0.12, "offset": -136.0},
		{"base": "tower", "lane": "top", "index": 1, "t": 0.42, "offset": 136.0},
		{"base": "tower", "lane": "bot", "index": 2, "t": 0.12, "offset": 136.0},
		{"base": "tower", "lane": "bot", "index": 1, "t": 0.42, "offset": -136.0},
		# A friendly church out in the field: PrayerAction only works on friendly
		# churches, so it is a forward objective in own jungle, not base furniture.
		{"base": "church", "lane": "mid", "pos": Vector2(896, 1152)},
		# Neutrals: lumbermill and mine safe in own jungle, camp and outpost
		# contested near the river, blacksmith on the far jungle flank.
		{"base": "mine", "neutral": true, "pos": Vector2(640, 480)},
		{"base": "lumbermill", "neutral": true, "pos": Vector2(330, 380)},
		{"base": "blacksmith", "neutral": true, "pos": Vector2(500, 1180)},
		{"base": "camp", "neutral": true, "pos": Vector2(960, 1180)},
		{"base": "outpost", "neutral": true, "pos": Vector2(960, 400)},
	]

	return {
		"name": "left_right_three_lane_map",
		"seed": 1206,
		"size": size,
		"camera_limit": Vector2(1056, 768),
		"zoom_limit": Vector2(0.38, 2.0),
		"neutrals": ["mine", "blacksmith", "lumbermill", "camp", "outpost"],
		"lanes": [
			{"name": "top", "points": top_lane},
			{"name": "mid", "points": mid_lane},
			{"name": "bot", "points": bot_lane},
		],
		"base_rects": [base],
		"river_half": river_half,
		"river_width": 60.0,
		"blue_buildings": blue,
		# Jungle. Blue-side blobs only; the forge's rotation gives the red half the
		# same forest rotated 180 degrees. The blobs are placed in the ground a lane
		# does NOT cross — the wedge between the top lane and the mid lane, the wedge
		# between the mid lane and the bot lane, and the pockets outside the base —
		# because a jungle a lane runs through gets carved away and ends up as open
		# grass, which is how the previous draft lost its forest.
		"jungle": blobs([
			blob(Vector2(640, 420), 168.0, 0.6),
			blob(Vector2(880, 540), 132.0, 2.1),
			blob(Vector2(760, 280), 116.0, 3.6),
			blob(Vector2(940, 180), 104.0, 5.0),
			blob(Vector2(520, 600), 128.0, 1.5),
			blob(Vector2(1000, 420), 112.0, 4.4),
			blob(Vector2(640, 1116), 168.0, 1.4),
			blob(Vector2(880, 996), 132.0, 4.4),
			blob(Vector2(760, 1256), 116.0, 5.6),
			blob(Vector2(940, 1356), 104.0, 1.9),
			blob(Vector2(520, 940), 128.0, 2.7),
			blob(Vector2(1000, 1116), 112.0, 3.8),
			blob(Vector2(150, 150), 124.0, 0.9),
			blob(Vector2(150, 1386), 124.0, 3.1),
			blob(Vector2(330, 1250), 112.0, 2.4),
			blob(Vector2(330, 320), 112.0, 4.2),
		]),
		# Clearings INSIDE the forest, not open ground beside it: a clearing about
		# half the radius of the grove it sits in is what gives a shipping-map forest
		# its holes. A field bigger than the grove that contains it deletes the grove.
		"fields": blobs([
			blob(Vector2(640, 420), 76.0, 1.2),
			blob(Vector2(880, 540), 64.0, 2.6),
			blob(Vector2(640, 1116), 76.0, 0.7),
			blob(Vector2(880, 996), 64.0, 3.9),
			blob(Vector2(1056, 460), 96.0, 0.4),
			blob(Vector2(960, 660), 72.0, 4.1),
			blob(Vector2(960, 876), 72.0, 3.4),
		]),
		# Bridgeheads: a paved plaza at each river crossing (the bot bridgehead is
		# the top one's rotation twin). Camps, the mine, the lumbermill, the
		# blacksmith, the outpost and the church get grass clearings instead, which
		# is what the shipping maps do and what keeps paving shaped like roads.
		"plazas": blobs([
			blob(Vector2(1056, 768), 96.0, 1.7, 0.08),
			blob(Vector2(1056, 192), 80.0, 0.5, 0.10),
		]),
		"clearings": blobs([
			blob(Vector2(640, 480), 72.0, 1.1, 0.12),
			blob(Vector2(330, 380), 72.0, 4.2, 0.12),
			blob(Vector2(500, 1180), 72.0, 2.4, 0.12),
			blob(Vector2(960, 1180), 72.0, 5.3, 0.12),
			blob(Vector2(960, 400), 72.0, 3.4, 0.12),
			blob(Vector2(896, 1152), 76.0, 0.8, 0.10),
		]),
		"trails": [
			# top lane -> mid lane, through own jungle; and mid lane -> bot lane.
			PackedVector2Array([Vector2(320, 430), Vector2(560, 520), Vector2(820, 620), Vector2(1000, 712)]),
			PackedVector2Array([Vector2(1000, 824), Vector2(820, 916), Vector2(560, 1016), Vector2(340, 1120)]),
			# The river bank road: one path along each bank, joining the three
			# bridgeheads (the rotate twin runs along the far bank).
			PackedVector2Array([Vector2(990, 300), Vector2(1020, 520), Vector2(1000, 700), Vector2(1020, 1010), Vector2(1000, 1240)]),
		],
		"wall_segments": _three_lane_walls(),
		"expect_lane_count": 3,
	}


# Extra wall runs in 64px cells, blue side only; the forge mirrors each run and
# carves a gap wherever a lane runs through it, so a base gate is a lane that
# passes rather than something this file has to place exactly. The base perimeter
# itself is generated from `base_rects` (see map_forge.gd), not authored here.
static func _one_lane_walls() -> Array[Dictionary]:
	return [
		# Bridgehead barricades on the near bank, north of the road.
		{"side": "blue", "from": Vector2i(10, 5), "to": Vector2i(10, 6)},
		# A grove wall along the south jungle, and (mirrored) the north-east one.
		{"side": "blue", "from": Vector2i(9, 13), "to": Vector2i(11, 13)},
	]


static func _three_lane_walls() -> Array[Dictionary]:
	return [
		# Gate funnels: two stubs beside each gate so units funnel out of the base
		# through one opening instead of spilling across the whole wall.
		{"side": "blue", "from": Vector2i(2, 6), "to": Vector2i(2, 6)},
		{"side": "blue", "from": Vector2i(5, 6), "to": Vector2i(5, 6)},
		{"side": "blue", "from": Vector2i(8, 9), "to": Vector2i(8, 9)},
		{"side": "blue", "from": Vector2i(8, 14), "to": Vector2i(8, 14)},
		{"side": "blue", "from": Vector2i(2, 17), "to": Vector2i(2, 17)},
		{"side": "blue", "from": Vector2i(5, 17), "to": Vector2i(5, 17)},
		# Crossing barricades: a stub short of each bridge so the crossing reads
		# as a chokepoint instead of an open field.
		{"side": "blue", "from": Vector2i(15, 9), "to": Vector2i(15, 10)},
		{"side": "blue", "from": Vector2i(13, 1), "to": Vector2i(14, 1)},
		# Jungle runs shaping the field between lanes.
		{"side": "blue", "from": Vector2i(11, 9), "to": Vector2i(12, 9)},
		{"side": "blue", "from": Vector2i(10, 19), "to": Vector2i(12, 19)},
	]
