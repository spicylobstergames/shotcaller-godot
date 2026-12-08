extends Node

# =============================================================================
# Map lab (tools/map_forge/map_lab.gd + map_lab.tscn) — headless map
# inspection + rendering
# =============================================================================
# Dev tooling for authoring maps without a GUI. It loads a map scene, prints
# what its TileSets actually offer (sources, tiles, terrain), prints what the
# map actually paints (per-layer used cells + tile histogram), checks the
# runtime contract, and composites the map — tiles, props and building sprites
# — into a PNG so a level can be judged by eye.
#
# It reads the map through the SAME helpers the editors use
# (addons/map_editor/tile_brush_logic.gd: paintable_layers /
# named_tile_source_id / keeps_whole_tile_set), so what it reports is what the
# editors would paint, not a second interpretation of the scene.
#
# Run:
#   .tools/godot/Godot_v4.7.2-stable_linux.x86_64 --headless --path . \
#       -s res://tools/map_forge/map_lab.gd -- --inspect res://map/maps/one_lane_map.tscn
#   ... -- --sheets  res://map/maps/one_lane_map.tscn .map-preview
#   ... -- --preview res://map/maps/one_lane_map.tscn .map-preview/one_lane.png --annotate
#
# Output paths may be given relative to res:// (".map-preview/x.png"); they are
# globalized so renders land in the checkout and nowhere else.
# =============================================================================

const TileBrush := preload("res://addons/map_editor/tile_brush_logic.gd")
const MapValidator := preload("res://addons/map_editor/map_validator.gd")
const BuildingLogic := preload("res://addons/map_editor/building_logic.gd")

const SHEET_SCALE := 8
const MAX_SHEET_COLUMNS := 12
const CLEAR_COLOR := Color(0.180392, 0.133333, 0.184314, 1.0)
const LANE_COLOR := Color(1.0, 0.85, 0.2, 0.8)
const BLUE_FOOTPRINT_COLOR := Color(0.35, 0.75, 1.0, 0.9)
const RED_FOOTPRINT_COLOR := Color(1.0, 0.45, 0.4, 0.9)

# Sprite subtrees that are UI, not scenery (a building's hud/collisions nodes
# would otherwise paint its selection circle and hp bar into the preview, and
# its minimap symbol would double-draw the body).
const SKIP_SUBTREES := ["hud", "collisions", "animations", "symbol", "symbol_border"]


func _ready() -> void:
	var args: PackedStringArray = PackedStringArray(OS.get_cmdline_user_args())
	if args.is_empty():
		print("usage: --inspect|--sheets|--preview <map.tscn> [out] [--annotate]")
		get_tree().quit(2)
		return

	var command := String(args[0])
	var map_path := String(args[1]) if args.size() > 1 else "res://map/maps/one_lane_map.tscn"
	var out := _project_path(String(args[2])) if args.size() > 2 and not String(args[2]).begins_with("--") else ""
	var annotate := args.has("--annotate")
	var tiles_only := args.has("--tiles-only")

	var packed: PackedScene = load(map_path) as PackedScene
	if packed == null:
		print("FAILED to load %s" % map_path)
		get_tree().quit(1)
		return
	var map: Node = packed.instantiate()

	match command:
		"--inspect":
			_report_tiles(map)
			_report_painter(map)
			_report_contract(map)
		"--sheets":
			_report_tiles(map)
			_write_sheets(map, out if out != "" else _project_path(".map-preview"))
		"--preview":
			_write_preview(map, out, annotate, tiles_only)
		"--rules":
			var TileRules := preload("res://tools/map_forge/tile_rules.gd")
			var maps: PackedStringArray = PackedStringArray()
			for i in range(1, args.size()):
				if String(args[i]).ends_with(".tscn"):
					maps.append(String(args[i]))
			if maps.is_empty():
				maps = TileRules.SOURCE_MAPS
			print("== LEARNED TILE GRAMMAR ==")
			print(TileRules.describe(TileRules.learn(maps), 6))
		_:
			print("unknown command %s" % command)
			map.free()
			get_tree().quit(2)
			return

	map.free()
	get_tree().quit(0)


func _project_path(path: String) -> String:
	if path.begins_with("/"):
		return path
	return ProjectSettings.globalize_path(path)


# ---------------------------------------------------------------------------
# What the TileSets offer
# ---------------------------------------------------------------------------

func _report_tiles(map: Node) -> void:
	print("== TILESETS ==")
	var seen: Dictionary = {}
	for entry in TileBrush.paintable_layers(map):
		var layer: TileMapLayer = map.get_node_or_null(String(entry["path"])) as TileMapLayer
		if layer == null or layer.tile_set == null or seen.has(layer.tile_set):
			continue
		seen[layer.tile_set] = true
		var tile_set: TileSet = layer.tile_set
		var terrain_sets := int(tile_set.call("get_terrain_set_count")) if tile_set.has_method("get_terrain_set_count") else -1
		var physics_layers := int(tile_set.call("get_physics_layer_count")) if tile_set.has_method("get_physics_layer_count") else -1
		print("layer %-13s tile_set=%s tile_size=%s terrain_sets=%d physics_layers=%d" % [
			String(entry["name"]), tile_set.resource_path, tile_set.tile_size,
			terrain_sets, physics_layers,
		])
		for i in tile_set.get_source_count():
			var source_id: int = tile_set.get_source_id(i)
			var source: TileSetAtlasSource = tile_set.get_source(source_id) as TileSetAtlasSource
			if source == null or source.texture == null:
				continue
			var tex: Texture2D = source.texture
			var named := String(source.resource_name).strip_edges()
			var tile_count := source.get_tiles_count()
			var terrain_count := 0
			var terrain_ids: Dictionary = {}
			var polygons := 0
			var has_polygon_api := source.has_method("get_tile_polygon_count")
			var has_terrain_api := source.has_method("get_tile_terrain")
			for t in tile_count:
				var coords: Vector2i = source.get_tile_id(t)
				if has_polygon_api and int(source.call("get_tile_polygon_count", coords)) > 0:
					polygons += 1
				elif has_terrain_api:
					var terrain: int = int(source.call("get_tile_terrain", coords))
					if terrain >= 0:
						terrain_count += 1
						terrain_ids[terrain] = int(terrain_ids.get(terrain, 0)) + 1
			var atlas_coords: Array = []
			for t in tile_count:
				atlas_coords.append(source.get_tile_id(t))
			print("  source %d name='%s' tex=%s %dx%d region=%s tiles=%d terrain-tagged=%d terrains=%s" % [
				source_id, named if named != "" else "(unnamed)",
				tex.resource_path.get_file(), tex.get_width(), tex.get_height(),
				source.texture_region_size, tile_count,
				polygons if has_polygon_api else terrain_count,
				terrain_ids if not terrain_ids.is_empty() else "{}",
			])
			print("    atlas: %s" % str(atlas_coords))
	print("layer->own source: %s" % ", ".join(_own_source_notes(map)))


func _own_source_notes(map: Node) -> PackedStringArray:
	var notes: PackedStringArray = []
	for entry in TileBrush.paintable_layers(map):
		var layer: TileMapLayer = map.get_node_or_null(String(entry["path"])) as TileMapLayer
		if layer == null or layer.tile_set == null:
			continue
		var kind := String(entry["kind"])
		if TileBrush.keeps_whole_tile_set(map, layer, kind):
			notes.append("%s=WHOLE" % String(entry["name"]))
		else:
			notes.append("%s=src%d" % [String(entry["name"]),
					TileBrush.named_tile_source_id(layer.tile_set, String(entry["name"]))])
	return notes


# ---------------------------------------------------------------------------
# What the map paints
# ---------------------------------------------------------------------------

func _report_painter(map: Node) -> void:
	print("== PAINTED CELLS ==")
	var tile_px := int(map.get("tile_size"))
	var map_size: Vector2 = map.get("size")
	var grid_x_total := int(ceilf(map_size.x / float(tile_px)))
	var grid_y_total := int(ceilf(map_size.y / float(tile_px)))
	for entry in TileBrush.paintable_layers(map):
		var layer: TileMapLayer = map.get_node_or_null(String(entry["path"])) as TileMapLayer
		if layer == null:
			continue
		var cells: Array[Vector2i] = layer.get_used_cells()
		var histogram: Dictionary = {}
		var sources: Dictionary = {}
		var alternates: Dictionary = {}
		var min_x := 999999
		var min_y := 999999
		var max_x := -999999
		var max_y := -999999
		for coords in cells:
			min_x = mini(min_x, coords.x)
			min_y = mini(min_y, coords.y)
			max_x = maxi(max_x, coords.x)
			max_y = maxi(max_y, coords.y)
			var source_id: int = layer.get_cell_source_id(coords)
			var atlas: Vector2i = layer.get_cell_atlas_coords(coords)
			var alt: int = layer.get_cell_alternative_tile(coords)
			histogram["%d:%s:%d" % [source_id, atlas, alt]] = int(histogram.get("%d:%s:%d" % [source_id, atlas, alt], 0)) + 1
			sources[source_id] = int(sources.get(source_id, 0)) + 1
			if alt != 0:
				alternates[alt] = int(alternates.get(alt, 0)) + 1
		var pairs: Array = []
		for key in histogram:
			pairs.append([int(histogram[key]), String(key)])
		pairs.sort_custom(func(a, b): return int(a[0]) > int(b[0]))
		var top: PackedStringArray = []
		for i in mini(6, pairs.size()):
			top.append("%s x%d" % [String(pairs[i][1]), int(pairs[i][0])])
		var cell_size: Vector2i = layer.tile_set.tile_size if layer.tile_set != null else Vector2i.ZERO
		print("%-14s kind=%-6s cells=%5d cell=%-7s bounds=%s..%s modulate=%-28s sources=%s alt=%s" % [
			String(entry["name"]), String(entry["kind"]), cells.size(), cell_size,
			Vector2i(min_x, min_y), Vector2i(max_x, max_y), layer.modulate, sources, alternates,
		])
		if not top.is_empty():
			print("   top tiles: %s" % ", ".join(top))
		if String(entry["kind"]) == "walls":
			var refusal := TileBrush.walls_guard_message(map, String(entry["kind"]), layer)
			if refusal != "":
				print("   GUARD: %s" % refusal)
		var covered_x := int(ceilf(float(max_x + 1) * cell_size.x / float(tile_px)))
		var covered_y := int(ceilf(float(max_y + 1) * cell_size.y / float(tile_px)))
		print("   covers %dx%d of the %dx%d tile grid" % [covered_x, covered_y, grid_x_total, grid_y_total])

	print("== MIRROR SYMMETRY (editors mirror 180deg around the map center) ==")
	var mirror_size: Vector2 = Vector2(map.get("size"))
	for entry in TileBrush.paintable_layers(map):
		var layer: TileMapLayer = map.get_node_or_null(String(entry["path"])) as TileMapLayer
		if layer == null or layer.tile_set == null:
			continue
		var cells: Array[Vector2i] = layer.get_used_cells()
		var cell_lookup: Dictionary = {}
		for coords in cells:
			cell_lookup[coords] = true
		var mirrored := 0
		var shifted := 0
		for coords in cells:
			var twin: Vector2i = TileBrush.mirrored_cell(coords, layer.tile_set.tile_size, mirror_size)
			if cell_lookup.has(twin):
				mirrored += 1
			elif cell_lookup.has(twin + Vector2i.ONE):
				shifted += 1
		print("%-14s cells=%5d twins=%5d twin+1=%5d" % [String(entry["name"]), cells.size(), mirrored, shifted])


func _report_contract(map: Node) -> void:
	print("== VALIDATOR ==")
	var problems: Array = MapValidator.new().validate(map)
	for problem in problems:
		print("  %s: %s" % [String(problem["level"]), String(problem["message"])])
	if problems.is_empty():
		print("  clean")
	print("  size=%s tile_size=%s camera_limit=%s zoom_limit=%s fog_of_war=%s neutrals=%s" % [
		map.get("size"), map.get("tile_size"), map.get("camera_limit"),
		map.get("zoom_limit"), map.get("fog_of_war"), map.get("neutrals")])
	var lanes: Node = map.get_node_or_null("lanes")
	if lanes != null:
		for lane in lanes.get_children():
			var line := lane as Line2D
			if line == null:
				continue
			var count := line.get_point_count()
			print("  lane %-5s points=%d first=%s last=%s width=%.0f" % [
				lane.name, count, line.get_point_position(0),
				line.get_point_position(count - 1), line.width])
	for team in BuildingLogic.TEAM_DIRECTORIES:
		var team_node: Node = map.get_node_or_null("buildings/" + team)
		if team_node == null:
			continue
		for building in team_node.get_children():
			print("  building %-5s %-12s pos=%-22s subtype=%-9s team=%s radius=%s" % [
				team, building.name, building.position, building.get("subtype"), building.get("team"),
				_selection_radius(building)])


func _selection_radius(building: Node) -> String:
	var shape_node: Node = building.get_node_or_null("collisions/select")
	var circle := shape_node as CollisionShape2D
	if circle != null and circle.shape is CircleShape2D:
		return "%.0f" % (circle.shape as CircleShape2D).radius
	return "?"


# ---------------------------------------------------------------------------
# Contact sheets: every tile of every source, upscaled, in TileSet order
# ---------------------------------------------------------------------------

func _write_sheets(map: Node, out_dir: String) -> void:
	DirAccess.make_dir_recursive_absolute(out_dir)
	var seen: Dictionary = {}
	for entry in TileBrush.paintable_layers(map):
		var layer: TileMapLayer = map.get_node_or_null(String(entry["path"])) as TileMapLayer
		if layer == null or layer.tile_set == null or seen.has(layer.tile_set):
			continue
		seen[layer.tile_set] = true
		var tiles: Array = []
		for i in layer.tile_set.get_source_count():
			var source_id: int = layer.tile_set.get_source_id(i)
			var source: TileSetAtlasSource = layer.tile_set.get_source(source_id) as TileSetAtlasSource
			if source == null or source.texture == null:
				continue
			for t in source.get_tiles_count():
				tiles.append([source_id, source.get_tile_id(t)])
		if tiles.is_empty():
			continue
		var columns := mini(MAX_SHEET_COLUMNS, tiles.size())
		var rows := int(ceil(float(tiles.size()) / float(columns)))
		var tile_px := 1
		for pair in tiles:
			var source: TileSetAtlasSource = layer.tile_set.get_source(int(pair[0])) as TileSetAtlasSource
			tile_px = maxi(tile_px, maxi(source.texture_region_size.x, source.texture_region_size.y))
		var cell_px := maxi(tile_px * SHEET_SCALE, 32)
		var columns_out := columns
		var canvas := Image.create(columns_out * (cell_px + 2) + 2, rows * (cell_px + 2) + 2, false, Image.FORMAT_RGBA8)
		canvas.fill(Color(0.10, 0.10, 0.12, 1.0))
		for index in tiles.size():
			var source_id := int(tiles[index][0])
			var coords: Vector2i = tiles[index][1]
			var col := index % columns_out
			var row := index / columns_out
			var origin := Vector2i(col * (cell_px + 2) + 2, row * (cell_px + 2) + 2)
			var sub := _tile_image(layer.tile_set, source_id, coords, 0)
			if sub == null:
				continue
			sub.resize(cell_px, cell_px, Image.INTERPOLATE_NEAREST)
			canvas.blend_rect(sub, Rect2i(Vector2i.ZERO, sub.get_size()), origin)
			if index + 1 < tiles.size() and int(tiles[index + 1][0]) != source_id:
				canvas.fill_rect(Rect2i(origin.x + cell_px, origin.y, 2, cell_px), Color(1, 0.2, 0.8, 1))
		var path := "%s/sheet_%s.png" % [out_dir, String(entry["name"]).to_lower().replace(" ", "_")]
		if canvas.save_png(path) == OK:
			print("sheet -> %s (%d tiles, %dx%d cells of %dpx, row-major: index = row*%d + col)"
					% [path, tiles.size(), columns_out, rows, cell_px, columns_out])


# ---------------------------------------------------------------------------
# Map preview: tiles in draw order, then props/buildings y-sorted, then overlays
# ---------------------------------------------------------------------------

func _write_preview(map: Node, out: String, annotate: bool, tiles_only := false) -> void:
	var map_size: Vector2 = Vector2(map.get("size"))
	var w := int(map_size.x)
	var h := int(map_size.y)
	var canvas := Image.create(w, h, false, Image.FORMAT_RGBA8)
	canvas.fill(CLEAR_COLOR)

	for entry in TileBrush.paintable_layers(map):
		var layer: TileMapLayer = map.get_node_or_null(String(entry["path"])) as TileMapLayer
		if layer == null or layer.tile_set == null:
			continue
		_paint_layer(canvas, layer)

	var sprites: Array = []
	var sprite_groups: Array = [] if tiles_only else ["props", "buildings"]
	for group_name in sprite_groups:
		var group: Node = map.get_node_or_null(group_name)
		if group != null:
			_collect_sprites(group, sprites)
	sprites.sort_custom(func(a, b): return float(a["sort_y"]) < float(b["sort_y"]))
	for sprite in sprites:
		var texture: Texture2D = sprite["texture"] as Texture2D
		var blitted := _sprite_image(texture, bool(sprite["flip_h"]), float(sprite["scale"]), Vector2i(w, h))
		if blitted == null:
			continue
		var size: Vector2i = blitted.get_size()
		var center: Vector2 = sprite["center"]
		var origin := Vector2i(int(roundf(center.x - size.x / 2.0)), int(roundf(center.y - size.y / 2.0)))
		var region := Rect2i(Vector2i.ZERO, size)
		# Clip to the canvas: a sprite whose anchor sits outside the map would
		# otherwise make blend_rect reject the whole blit.
		var left := maxi(0, -origin.x)
		var top := maxi(0, -origin.y)
		origin += Vector2i(left, top)
		region = Rect2i(Vector2i(left, top), Vector2i(
				mini(size.x - left, w - origin.x), mini(size.y - top, h - origin.y)))
		if region.size.x <= 0 or region.size.y <= 0:
			continue
		canvas.blend_rect(blitted, region, origin)

	if annotate:
		var lanes: Node = map.get_node_or_null("lanes")
		if lanes != null:
			for lane in lanes.get_children():
				var line := lane as Line2D
				if line == null:
					continue
				var points: PackedVector2Array = line.points
				var base: Vector2 = line.global_position
				for i in range(points.size() - 1):
					_draw_line(canvas, base + points[i], base + points[i + 1], LANE_COLOR, 3)
				for point in points:
					_draw_ring(canvas, base + point, 12.0, LANE_COLOR)
		for team in BuildingLogic.TEAM_DIRECTORIES:
			var team_node: Node = map.get_node_or_null("buildings/" + team)
			if team_node == null:
				continue
			var ring_color := BLUE_FOOTPRINT_COLOR if team == "blue" else RED_FOOTPRINT_COLOR
			for building in team_node.get_children():
				var radius := 40.0
				var shape_node: Node = building.get_node_or_null("collisions/select")
				var circle := shape_node as CollisionShape2D
				if circle != null and circle.shape is CircleShape2D:
					radius = (circle.shape as CircleShape2D).radius
				_draw_ring(canvas, building.global_position, radius, ring_color)

	var path := out if out != "" else _project_path(".map-preview/preview.png")
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if canvas.save_png(path) == OK:
		print("preview -> %s (%dx%d)" % [path, w, h])
	else:
		print("preview save FAILED -> %s" % path)


func _paint_layer(canvas: Image, layer: TileMapLayer) -> void:
	var tile_set: TileSet = layer.tile_set
	var cell_size: Vector2i = tile_set.tile_size
	var cache: Dictionary = {}
	for coords in layer.get_used_cells():
		var source_id: int = layer.get_cell_source_id(coords)
		var atlas: Vector2i = layer.get_cell_atlas_coords(coords)
		var alt: int = layer.get_cell_alternative_tile(coords)
		var key := "%d:%s:%d" % [source_id, atlas, alt]
		var sub: Image = cache.get(key)
		if sub == null:
			sub = _tile_image(tile_set, source_id, atlas, alt)
			if sub == null:
				continue
			if layer.modulate != Color.WHITE:
				sub = _modulated(sub, layer.modulate)
			cache[key] = sub
		canvas.blend_rect(sub, Rect2i(Vector2i.ZERO, sub.get_size()), coords * cell_size)


# The atlas region for one tile, as its own Image, flips applied.
func _tile_image(tile_set: TileSet, source_id: int, atlas: Vector2i, alt: int) -> Image:
	var source: TileSetAtlasSource = tile_set.get_source(source_id) as TileSetAtlasSource
	if source == null or source.texture == null:
		return null
	var full: Image = source.texture.get_image()
	if full == null:
		return null
	if full.is_compressed():
		full.decompress()
	var region: Rect2i = source.get_tile_texture_region(atlas)
	if region.size.x <= 0 or region.size.y <= 0:
		return null
	var sub: Image = full.get_region(region)
	# Godot 4 alternative-tile transform bits (rotate 1024, flip V 2048, flip H 4096).
	if alt & 4096:
		sub.flip_x()
	if alt & 2048:
		sub.flip_y()
	if alt & 1024:
		sub.transpose()
	return sub


func _modulated(image: Image, modulate: Color) -> Image:
	var copy: Image = image.duplicate()
	var size: Vector2i = copy.get_size()
	for y in size.y:
		for x in size.x:
			var c: Color = copy.get_pixel(x, y)
			copy.set_pixel(x, y, Color(c.r * modulate.r, c.g * modulate.g, c.b * modulate.b, c.a * modulate.a))
	return copy


func _sprite_image(texture: Texture2D, flip_h: bool, scale: float, max_size: Vector2i) -> Image:
	if texture == null:
		return null
	var source: Image = texture.get_image()
	if source == null:
		return null
	# duplicate() first: an imported texture's Image is shared with every sprite
	# that uses it, and flip/resize mutate it in place.
	var image: Image = source.duplicate()
	if image.is_compressed():
		image.decompress()
	if flip_h:
		image.flip_x()
	if not is_finite(scale) or scale <= 0.0:
		scale = 1.0
	var target := Vector2i(int(roundf(image.get_width() * scale)), int(roundf(image.get_height() * scale)))
	if target.x < 1 or target.y < 1 or target.x > max_size.x or target.y > max_size.y:
		print("   skipped sprite %s scaled to %s (map is %s)" % [texture.resource_path, target, max_size])
		return null
	if target != image.get_size():
		image.resize(target.x, target.y, Image.INTERPOLATE_NEAREST)
	return image


func _collect_sprites(node: Node, out: Array) -> void:
	if SKIP_SUBTREES.has(node.name):
		return
	var sprite := node as Sprite2D
	if sprite != null:
		var texture: Texture2D = null
		var animated := node as AnimatedSprite2D
		if animated != null:
			if animated.sprite_frames != null and animated.sprite_frames.get_animation_names().size() > 0:
				var animation := String(animated.animation)
				if not animated.sprite_frames.has_animation(animation):
					animation = String(animated.sprite_frames.get_animation_names()[0])
				texture = animated.sprite_frames.get_frame_texture(animation, animated.frame)
		else:
			texture = sprite.texture
		if texture != null:
			out.append({
				"texture": texture,
				"center": sprite.global_position + Vector2(sprite.offset),
				"scale": absf(sprite.scale.x),
				"flip_h": sprite.flip_h,
				"sort_y": sprite.global_position.y,
			})
	for child in node.get_children():
		_collect_sprites(child, out)


func _draw_line(canvas: Image, a: Vector2, b: Vector2, color: Color, width: int) -> void:
	var steps := int(maxf(absf(b.x - a.x), absf(b.y - a.y)))
	for i in steps + 1:
		var point: Vector2 = a.lerp(b, float(i) / float(maxi(1, steps)))
		for oy in range(-(width / 2), width / 2 + 1):
			for ox in range(-(width / 2), width / 2 + 1):
				_set_pixel(canvas, int(roundf(point.x)) + ox, int(roundf(point.y)) + oy, color)


func _draw_ring(canvas: Image, center: Vector2, radius: float, color: Color) -> void:
	var steps := maxi(32, int(radius * 4.0))
	for i in steps:
		var angle := TAU * float(i) / float(steps)
		var point: Vector2 = center + Vector2(cos(angle), sin(angle)) * radius
		_set_pixel(canvas, int(roundf(point.x)), int(roundf(point.y)), color)
		_set_pixel(canvas, int(roundf(point.x)) + 1, int(roundf(point.y)), color)
		_set_pixel(canvas, int(roundf(point.x)), int(roundf(point.y)) + 1, color)


func _set_pixel(canvas: Image, x: int, y: int, color: Color) -> void:
	var size: Vector2i = canvas.get_size()
	if x < 0 or y < 0 or x >= size.x or y >= size.y:
		return
	var existing: Color = canvas.get_pixel(x, y)
	var alpha := color.a
	if alpha >= 1.0:
		canvas.set_pixel(x, y, color)
		return
	canvas.set_pixel(x, y, Color(
			existing.r + (color.r - existing.r) * alpha,
			existing.g + (color.g - existing.g) * alpha,
			existing.b + (color.b - existing.b) * alpha,
			maxf(existing.a, alpha)))
