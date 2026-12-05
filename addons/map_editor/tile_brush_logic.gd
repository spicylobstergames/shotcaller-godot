extends RefCounted

# =============================================================================
# Tile brush logic (addons/map_editor/tile_brush_logic.gd)
# =============================================================================
# Pure, editor-free helpers for the plugin's tile-painting mode — the sibling
# of lane_logic.gd / building_logic.gd. Everything that decides WHICH layer a
# brush targets, WHICH cell(s) a click covers, and WHERE its mirrored twin
# lives lives here so it runs in the headless unit suite
# (tests/unit/test_tile_brush_logic.gd); the plugin only forwards editor
# input/output to these functions.
#
# Contract being honored (map_validator.gd / base_map.gd / pathfind/
# navigation.gd):
#   - tiles/walls/Walls and tiles/trees/Trees are the contract layers gameplay
#     reads by name (base_map.gd @onready, navigation.gd jump points), and
#     tiles/ground/Ground is the required autotiling base layer;
#   - tiles/ground holds one TileMapLayer per ground texture (Ground, Grass,
#     Grass Dark, Mud, Brick Old, Brick, Brick Square, Water) and EVERY ONE OF
#     THEM IS AUTHOR-ORDERABLE — the tree order of that container is the draw
#     order, and PackedScene saves it, so a reordered map stays reordered.
#     pickers and paints work off whatever layers exist (paintable_layers),
#     never a hard-coded trio;
#   - the WALLS TileSet cell size must equal base_map's tile_size (navigation
#     grids walls cells by tile_size) — the validator fails otherwise, so the
#     brush refuses instead of painting a broken map;
#   - a walls cell's SOURCE ID picks its team (0 = blue, else red) — that is
#     why the dock's tile picker lists (source, atlas) pairs, not just atlas
#     coords;
#   - a layer paints with ONE tile set: the one it is named after (see the
#     "Which tile set a layer may paint with" section). The shipping maps'
#     ground TileSet holds one atlas source per ground texture and each ground
#     layer already paints only its own, so this is a gate on top of what the
#     maps already are, not a restructure of them. The two contract layers keep
#     their whole TileSet because Walls needs both of its team sources.
#
# Brush strokes paint one base_map TILE (tile_size px, default 64) worth of
# layer cells per click: ground runs 8px cells (8x8 cells per click), trees
# 24px (3x3), walls 64px (1x1). Cell math floors positions onto the layer's
# grid — the same convention TileMapLayer uses to place cells.
# =============================================================================

# tiles/ground's children are the ground layers: one per ground texture, in
# whatever order the author arranged them. CONTRACT_LAYERS are the two layers
# gameplay reads by name; their position in the pick list is fixed because
# their relative draw order is part of the map's look (trees over walls).
const GROUND_CONTAINER := "tiles/ground"
const CONTRACT_LAYERS := {
	"walls": "tiles/walls/Walls",
	"trees": "tiles/trees/Trees",
}


# Every layer the tile tools may paint, in the map's own draw order: the
# TileMapLayer children of tiles/ground first (tree order = the author's
# tailorable order), then walls, then trees. Each entry is
# {"path": <get_node path>, "name": <layer name>, "kind": "ground"|"walls"|"trees"}.
# kind is what makes the walls guard and the move rules decidable without
# re-deriving anything from the name.
static func paintable_layers(map_root: Node) -> Array[Dictionary]:
	var layers: Array[Dictionary] = []
	if map_root == null:
		return layers
	var container = map_root.get_node_or_null(GROUND_CONTAINER)
	if container != null:
		for child in container.get_children():
			if child is TileMapLayer:
				layers.append({
					"path": "%s/%s" % [GROUND_CONTAINER, child.name],
					"name": child.name,
					"kind": "ground",
				})
	for kind in CONTRACT_LAYERS:
		var node = map_root.get_node_or_null(CONTRACT_LAYERS[kind])
		if node is TileMapLayer:
			layers.append({"path": CONTRACT_LAYERS[kind], "name": node.name, "kind": kind})
	return layers


# The layer at a pick-list path, or null (missing node, or not a TileMapLayer —
# the editors log instead of crashing, as layer_for_brush used to).
static func layer_for_path(map_root: Node, path: String) -> TileMapLayer:
	if map_root == null or path == "":
		return null
	var layer = map_root.get_node_or_null(path)
	return layer if layer is TileMapLayer else null


# The pick list index a path sits at, or -1 when it is not paintable.
static func layer_index(map_root: Node, path: String) -> int:
	var layers := paintable_layers(map_root)
	for i in layers.size():
		if layers[i]["path"] == path:
			return i
	return -1


# Where a ground layer would land if it moved up (-1) or down (+1): the index
# the layer must be moved TO, in its parent's child list, or -1 when the move is
# impossible — a contract layer (their order is fixed), a layer that is not a
# child of tiles/ground, a path that is not there, or a move that would step off
# either end of the PAINTABLE set. Neighbours are counted among TileMapLayers
# only, so a stray non-layer node in tiles/ground can never make a move look
# possible when it would not change anything the author can see.
static func layer_move_target(map_root: Node, path: String, delta: int) -> int:
	var layer := layer_for_path(map_root, path)
	if layer == null:
		return -1
	var container = map_root.get_node_or_null(GROUND_CONTAINER)
	if container == null or layer.get_parent() != container:
		return -1
	var layers: Array = []
	for child in container.get_children():
		if child is TileMapLayer:
			layers.append(child)
	var index := layers.find(layer)
	if index < 0:
		return -1
	var target: int = index + delta
	if target < 0 or target >= layers.size():
		return -1
	# The neighbour's own index is the destination: moving past it lands on the
	# far side of it, which is exactly one slot in the paintable order whatever
	# else the container holds. Godot 4.7 name note: the accessor is
	# Node.get_index(); get_index_in_parent() does NOT exist here (probed on
	# 4.7.2: has_method("get_index_in_parent") is false, pinned by
	# _test_ground_order_watch). Calling it anyway is LOUD, not silent — the
	# dynamic call prints a SCRIPT ERROR, which this suite treats as a failure,
	# and aborts the function, whose caller then receives the default 0, and a 0
	# passed to move_child means "move to the top". (An earlier draft of this note
	# claimed the error yielded null and int(null) == 0; probed: int(null) is
	# itself a script error, and the abort happens before any conversion.)
	return int(layers[target].get_index())


# Move a GROUND layer up (-1) or down (+1) in the map's draw order, which is the
# tree order of tiles/ground's children. Returns true when it actually moved.
# Undo is `move_child(layer, <the index it had before>)` — capture the layer's
# index BEFORE calling this, and the pair is exactly reversible.
#
# This is the direct one-shot version: the two production editors queue the same
# move through their undo systems instead (map_editor.gd::_on_layer_move and
# map_editor_plugin.gd::_on_layer_move), because a move has to be one undo step,
# and both undo managers execute their do-methods at commit — so calling this
# there as well would move the layer twice. It stays here as the primitive the
# rules are expressed in, and it is what the tests drive.
static func move_layer(map_root: Node, path: String, delta: int) -> bool:
	var target := layer_move_target(map_root, path, delta)
	if target < 0:
		return false
	var layer := layer_for_path(map_root, path)
	var siblings: Array = layer.get_parent().get_children()
	var index := siblings.find(layer)
	if index < 0 or index == target:
		return false
	layer.get_parent().move_child(layer, target)
	return true




# Editor-camera click -> layer-local position. camera_xform is the edited
# node's Viewport.get_global_canvas_transform() — the 2D editor's pan/zoom in
# Godot 4.7 (see lane_logic.gd: the plain canvas_transform is identity in the
# editor, and get_global_transform_with_canvas never sees the camera).
static func viewport_to_local(layer: TileMapLayer, viewport_pos: Vector2, camera_xform: Transform2D) -> Vector2:
	return (camera_xform * layer.get_global_transform()).affine_inverse() * viewport_pos


# Layer-local position -> the layer cell under it.
static func viewport_to_cell(layer: TileMapLayer, viewport_pos: Vector2, camera_xform: Transform2D) -> Vector2i:
	return local_to_cell(layer, viewport_to_local(layer, viewport_pos, camera_xform))


static func local_to_cell(layer: TileMapLayer, local_pos: Vector2) -> Vector2i:
	var cell_size := cell_size_of(layer)
	if cell_size == Vector2i.ZERO:
		return Vector2i.ZERO
	return Vector2i((local_pos / Vector2(cell_size)).floor())


# The layer's TileSet cell size, or ZERO when it has no TileSet (callers
# guard).
static func cell_size_of(layer: TileMapLayer) -> Vector2i:
	if layer == null or layer.tile_set == null:
		return Vector2i.ZERO
	return layer.tile_set.tile_size


# The block of layer cells covering the map tile (map_tile_px, default 64)
# containing local_pos. A click paints whole map tiles so 8px ground cells
# fill a 64px square (8x8 cells) and 24px tree cells a 3x3 block, while
# 64px walls stay 1x1.
static func paint_cells_for_local(layer: TileMapLayer, local_pos: Vector2, map_tile_px: int) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	var cell_size := cell_size_of(layer)
	if cell_size == Vector2i.ZERO or map_tile_px <= 0:
		return cells
	var step := Vector2(cell_size)
	var block_origin := (local_pos / float(map_tile_px)).floor() * float(map_tile_px)
	var block_end := block_origin + Vector2(map_tile_px, map_tile_px)
	var first: Vector2i = Vector2i((block_origin / step).floor())
	var last: Vector2i = Vector2i(((block_end - step * 0.001) / step).floor())
	for x in range(first.x, last.x + 1):
		for y in range(first.y, last.y + 1):
			cells.append(Vector2i(x, y))
	return cells


# An n x n block of cells anchored at origin (detail painting: the dock's
# block-size choice). n <= 1 yields just the origin cell.
static func block_cells(origin: Vector2i, n: int) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	var size := maxi(n, 1)
	for x in size:
		for y in size:
			cells.append(origin + Vector2i(x, y))
	return cells


# Sensible block-size choices in cells for a layer with the given cell size:
# powers of two up to the map tile, always ending with the full-tile size.
# 8px ground -> [1, 2, 4, 8]; 24px trees -> [1, 2, 3]; 64px walls -> [1].
static func block_options_for(cell_size: Vector2i, map_tile_px: int) -> Array[int]:
	var options: Array[int] = [1]
	if cell_size.x <= 0 or cell_size.y <= 0 or map_tile_px <= 0:
		return options
	var max_n := int(ceil(float(map_tile_px) / float(mini(cell_size.x, cell_size.y))))
	var n := 1
	while n < max_n:
		n *= 2
		if n < max_n:
			options.append(n)
	if max_n > 1:
		options.append(max_n)
	return options


# A preview icon for a tile: the atlas region scaled (aspect kept, nearest-
# neighbor so pixel art stays crisp) to fit icon_px — UP or DOWN, since an
# 8px ground cell is invisible at native size. Callers pass the size they lay
# the preview out with: the shared tile picker (tile_picker.gd) asks for its
# 64px grid cell, which is what fits three of them in a row. null when the tile
# can't be read.
static func tile_icon(tile_set: TileSet, source_id: int, atlas_coords: Vector2i, icon_px: int = 96) -> Texture2D:
	if tile_set == null:
		return null
	var source = tile_set.get_source(source_id)
	if not (source is TileSetAtlasSource) or source.texture == null:
		return null
	if not source.has_tile(atlas_coords):
		return null
	var image: Image = source.texture.get_image()
	if image == null:
		return null
	if image.is_compressed():
		if image.decompress() != OK:
			return null
	var region: Rect2i = source.get_tile_texture_region(atlas_coords)
	if region.size.x <= 0 or region.size.y <= 0:
		return null
	var sub: Image = image.get_region(region)
	var scale := minf(float(icon_px) / region.size.x, float(icon_px) / region.size.y)
	sub.resize(maxi(1, int(region.size.x * scale)), maxi(1, int(region.size.y * scale)), Image.INTERPOLATE_NEAREST)
	return ImageTexture.create_from_image(sub)


# The mirrored twin of a cell: 180° rotation of the cell's center around the
# mirror area's center (the established formula from the old TileMap-based
# mirror_tiles.gd, kept verbatim as cell math: mirror_px - center - cell,
# floored onto the cell grid). Returns coords unchanged when there is no
# mirror area (mirror_size_px ZERO) — callers skip the twin write then.
static func mirrored_cell(coords: Vector2i, cell_size: Vector2i, mirror_size_px: Vector2) -> Vector2i:
	if mirror_size_px == Vector2.ZERO or cell_size == Vector2i.ZERO:
		return coords
	var step := Vector2(cell_size)
	var center := Vector2(coords) * step + step / 2.0
	return Vector2i(((mirror_size_px - center - step) / step).floor())


# The mirror area in pixels for a layer: the ported mirror_tiles.gd's
# map_size export wins, else the owning BaseMap's size, else ZERO (no mirror).
static func mirror_size_for(layer: TileMapLayer) -> Vector2:
	var export_size = layer.get("map_size")
	if export_size is Vector2 and export_size != Vector2.ZERO:
		return export_size
	var map := layer.get_owner() as BaseMap
	if map != null:
		return map.size
	return Vector2.ZERO


# Why the selected pick entry cannot move, phrased for the log, or "" when it can
# move in at least one direction. Built from the PICK LIST the dropdown was built
# from, not from a second walk of the tree, so this note and the greyed buttons are
# read off the same snapshot and cannot disagree.
#
# Why both editors log it when the selection lands: a disabled Godot Button never
# emits `pressed` from a real click, so greying alone is all the author would ever
# see for Walls, Trees, or a layer already at an end of the ground run. The host's
# pressed-path refusals (map_editor.gd / map_editor_plugin.gd `_on_layer_move`)
# still cover a request that arrives anyway.
static func move_refusal_note(layers: Array[Dictionary], path: String) -> String:
	if path == "" or layers.is_empty():
		return ""
	var selected: Dictionary = {}
	for entry in layers:
		if entry["path"] == path:
			selected = entry
			break
	if selected.is_empty():
		return "Move up/down disabled: '%s' is not a layer this map has." % path
	if selected["kind"] != "ground":
		return ("Move up/down disabled: '%s' is a contract layer — gameplay reads it by name, so its "
				+ "place in the draw order is fixed.") % path
	var ground_count := 0
	for entry in layers:
		if entry["kind"] != "ground":
			break  # the contract layers come after every ground layer
		ground_count += 1
	var ground_index := -1
	for i in ground_count:
		if layers[i]["path"] == path:
			ground_index = i
			break
	if ground_index < 0:
		return "Move up/down disabled: '%s' is not one of this map's tiles/ground layers." % path
	if ground_count == 1:
		return ("Move up/down disabled: '%s' is the only ground layer here, so there is nothing to draw "
				+ "it behind or over.") % path
	if ground_index == 0:
		return ("Move up disabled: '%s' is already the first tiles/ground layer, so it draws under every "
				+ "other ground layer. Move down works.") % path
	if ground_index == ground_count - 1:
		return ("Move down disabled: '%s' is already the last tiles/ground layer, so it draws over every "
				+ "other ground layer. Move up works.") % path
	return ""


# The walls guard, as a message ("" = fine): navigation.gd grids walls cells
# by base_map's tile_size, so painting walls on a TileSet with a different
# cell size would block the wrong pathfinding cells (the validator fails the
# map for exactly this). Only the walls KIND is checked — ground layers (8px)
# and trees (24px) TileSets legitimately differ, and every ground layer shares
# the ground TileSet.
static func walls_guard_message(map_root: Node, kind: String, layer: TileMapLayer) -> String:
	if layer == null or map_root == null:
		return ""
	# Guard the walls layer itself even when the caller's KIND is stale or empty:
	# kind comes from a pick-list snapshot, and a pick list that has not caught up
	# with the tree yet must not let an unguarded stroke into the one layer
	# navigation.gd grids by tile_size. Ground layers stay unguarded — an 8px ground
	# TileSet differing from tile_size is correct, not a defect.
	if kind != "walls" and layer != map_root.get_node_or_null(CONTRACT_LAYERS["walls"]):
		return ""
	var tile_size = map_root.get("tile_size")
	if layer.tile_set == null or not (tile_size is int or tile_size is float) or tile_size <= 0:
		return ""
	var expected := Vector2i(int(tile_size), int(tile_size))
	if layer.tile_set.tile_size != expected:
		return ("REFUSED: the walls TileSet cell size %s does not match tile_size %d — "
				+ "painted walls would block the wrong pathfinding cells.") % [layer.tile_set.tile_size, tile_size]
	return ""


# =============================================================================
# Which tile SET a layer may paint with
# =============================================================================
# A layer paints with exactly one tile set: the one it is named after.
#
# "Tile set" here means one TileSetAtlasSource — one texture and its tiles. The
# shipping ground TileSet ("Ground", 8x8) holds EIGHT of them across seven
# textures: 'Ground' (4 plain tiles from grass.png) and 'Grass' (the 47-tile
# autotiling set from the SAME grass.png — one texture, two tile sets, fill and
# autotiling), then 'Dark Grass', 'Brick', and four the maps never named
# (brick_old / brick_square / mud / water). Every one of its 1484 terrain peering
# bits points only at its OWN terrain (probed on 4.7.2: terrain ids 0..6 appear
# 188/188/188/252/228/220/220 times, each only inside its own source's bits).
# Nothing in that TileSet blends grass into mud, so keeping a layer to its own
# source costs no autotiling quality.
#
# The maps already paint nearly that way: in all three shipping maps every ground
# layer uses a single source — Ground->0, Grass->1, Grass Dark->2 ('Dark Grass'),
# Brick Old->4, Brick->3, Brick Square->5, Mud->6, Water->7 — with ONE exception,
# `Brick Square`, which also carries 180 `Brick`-source cells in three_lane_map
# (15 in one_lane_map, none in campaign_map). Those cells stay put (DECISIONS.md
# D20); what changes is that nothing new can be painted that way.
#
# The two CONTRACT layers are the exception to the rule, and it is a gameplay one:
# the Walls TileSet's sources ARE teams (0 = blue, else red), so narrowing 'Walls'
# to one source would make it impossible to paint the enemy's walls. Walls and
# Trees therefore keep their whole TileSet — each already uses exactly one TileSet,
# the one it is named after.
#
# The mapping is derived from the LAYER NAME, never stored on the layer, so
# nothing has to be kept in sync: the name is what the dropdown shows, what the
# scaffold creates and what the author types.
# =============================================================================

# The atlas source a layer is named after, or -1 when its TileSet has nothing by
# that name. THREE tiers, tried in this order; within a tier the TileSet's own
# source order decides, so the answer is stable:
#   1. a source named EXACTLY after the layer ('Grass' names the 'Grass' layer);
#   2. a source named with the SAME WORDS in another order, so the 'Grass Dark'
#      layer finds the source the shipping TileSet calls 'Dark Grass';
#   3. the source's TEXTURE file name, so the four sources the shipping maps never
#      named (brick_old / brick_square / mud / water) answer to 'Brick Old',
#      'Brick Square', 'Mud' and 'Water'.
# Tier 1 before tier 3 is what the shipping TileSet needs: 'Ground' and 'Grass' are
# the same grass.png, so a name must win before a texture or the base layer would
# land on the autotiling set. Tier 1 before tier 2 is what a hand-built TileSet
# needs: if it carries both 'Grass Dark' and 'Dark Grass', the exact name wins.
static func named_tile_source_id(tile_set: TileSet, layer_name: String) -> int:
	if tile_set == null or layer_name.strip_edges() == "":
		return -1
	var want := _normalize_name(layer_name)
	var want_words := _name_words(want)
	if want == "":
		return -1
	for tier in [1, 2, 3]:
		for i in tile_set.get_source_count():
			var source_id: int = tile_set.get_source_id(i)
			var source = tile_set.get_source(source_id)
			if not (source is TileSetAtlasSource):
				continue
			var candidate := ""
			if tier == 3:
				if source.texture == null:
					continue
				candidate = _normalize_name(
						source.texture.resource_path.get_file().get_basename())
			else:
				candidate = _normalize_name(String(source.resource_name))
			if candidate == "":
				continue
			if tier == 1:
				if candidate == want:
					return source_id
			elif tier == 2:
				if _name_words(candidate) == want_words:
					return source_id
			elif candidate == want or _name_words(candidate) == want_words:
				return source_id
	return -1


# Does a tile set's name answer to a layer's name? Case-insensitive, '_' reads as
# a space, and the word ORDER may differ — the shipping TileSet names its
# dark-grass source 'Dark Grass' while all three shipping maps and the scaffold
# call the layer 'Grass Dark'. Public because the tests assert the mapping through
# names, not through source ids, which are an ordering detail. (The MAPPING is
# stricter than this predicate: named_tile_source_id tries exact names before
# reordered ones before textures.)
static func names_match(layer_name: String, tile_set_name: String) -> bool:
	var want := _normalize_name(layer_name)
	var offered := _normalize_name(tile_set_name)
	if want == "" or offered == "":
		return false
	return want == offered or _name_words(want) == _name_words(offered)


# Whether this layer paints its whole TileSet instead of one source. THE TREE
# DECIDES when a tree is available: being tiles/walls/Walls or tiles/trees/Trees
# is a fact about the node, while `kind` is a pick-list snapshot that can go stale
# (the M7 review pass found exactly that on the dock). A ground layer someone
# NAMED "Walls" is not one of the two, so it stays restricted to its own source
# whatever its snapshot kind claims. The snapshot decides only when the tree says
# nothing — no map_root, or a layer that is neither one of the two contract nodes
# nor a child of tiles/ground (which is where the editors' pick list takes its
# layers from): a stray layer sitting in tiles/walls is not a ground layer, and its
# pick entry says "walls", so it keeps the walls TileSet whole. Trusting the
# snapshot in that leftover case errs toward keeping Walls' two team sources
# paintable, never toward clipping a map.
static func keeps_whole_tile_set(map_root: Node, layer: TileMapLayer, kind: String) -> bool:
	if layer == null:
		return false
	if map_root != null:
		for contract_path in CONTRACT_LAYERS:
			if layer == map_root.get_node_or_null(CONTRACT_LAYERS[contract_path]):
				return true
		var ground: Node = map_root.get_node_or_null(GROUND_CONTAINER)
		if ground != null and layer.get_parent() == ground:
			return false
	return kind == "walls" or kind == "trees"


# The tile set a layer paints with: {source_id, name, tiles, offered} for a
# restricted layer, {} when the layer keeps its whole TileSet (nothing to
# report), and {"source_id": -1, ...} when it is restricted but its TileSet has
# nothing it is named after.
static func layer_palette(map_root: Node, layer: TileMapLayer, kind: String) -> Dictionary:
	if layer == null or layer.tile_set == null:
		return {"source_id": -1, "name": "", "tiles": 0, "offered": PackedStringArray()}
	if keeps_whole_tile_set(map_root, layer, kind):
		return {}
	var source_id := named_tile_source_id(layer.tile_set, layer.name)
	var offered := tile_set_names(layer.tile_set)
	if source_id < 0:
		return {"source_id": -1, "name": "", "tiles": 0, "offered": offered}
	return {"source_id": source_id, "name": source_label(layer.tile_set, source_id),
			"tiles": _source_tile_count(layer.tile_set, source_id), "offered": offered}


# Every tile set the TileSet offers, by name — the list a layer with no match is
# told to choose from. Unnamed sources report their texture's file name, because
# that is what the author sees in the FileSystem dock and what tier 3 matches on.
static func tile_set_names(tile_set: TileSet) -> PackedStringArray:
	var names := PackedStringArray()
	if tile_set == null:
		return names
	for i in tile_set.get_source_count():
		var source_id: int = tile_set.get_source_id(i)
		var label := source_label(tile_set, source_id)
		if label != "" and not names.has(label):
			names.append(label)
	return names


# What a source is called: its resource_name when it has one, else its texture's
# file basename, else "" (a source with neither has no honest name to report).
static func source_label(tile_set: TileSet, source_id: int) -> String:
	if tile_set == null or not tile_set.has_source(source_id):
		return ""
	var source = tile_set.get_source(source_id)
	if not (source is TileSetAtlasSource):
		return ""
	var named := String(source.resource_name).strip_edges()
	if named != "":
		return named
	if source.texture != null:
		return source.texture.resource_path.get_file().get_basename()
	return ""


# Every paintable (source_id, atlas_coords) for the layer's tile picker — which
# is now ONE tile set's tiles for a ground layer, and the whole TileSet's for the
# contract layers. Walls sources ARE teams (0 = blue, else red), so the picker
# must still carry the source id, not just atlas coords.
static func list_layer_tiles(map_root: Node, layer: TileMapLayer, kind: String) -> Array[Dictionary]:
	var tiles: Array[Dictionary] = []
	if layer == null or layer.tile_set == null:
		return tiles
	var whole := keeps_whole_tile_set(map_root, layer, kind)
	var own := -1
	if not whole:
		own = named_tile_source_id(layer.tile_set, layer.name)
	for i in layer.tile_set.get_source_count():
		var source_id: int = layer.tile_set.get_source_id(i)
		if not whole and source_id != own:
			continue
		var source = layer.tile_set.get_source(source_id)
		if source is TileSetAtlasSource:
			for t in source.get_tiles_count():
				tiles.append({"source_id": source_id, "atlas_coords": source.get_tile_id(t)})
	return tiles


# Why this tile cannot be painted on this layer, "" when it can. Called by both
# editors' paint paths BEFORE a stroke opens, so a refused stroke is never even
# started (the same shape as walls_guard_message). Erase passes -1 and is never
# refused: erasing does not pick a tile set.
static func tile_refusal_note(map_root: Node, layer: TileMapLayer, kind: String,
		source_id: int) -> String:
	if layer == null or layer.tile_set == null or source_id < 0:
		return ""
	if keeps_whole_tile_set(map_root, layer, kind):
		return ""
	var own := named_tile_source_id(layer.tile_set, layer.name)
	if own == source_id:
		return ""
	# Name only what is honestly known. The set the layer IS allowed is read off the
	# layer's own TileSet, so it gets a name — 'Grass Dark' answers to the source
	# that TileSet calls 'Dark Grass'. The number the click carried is only a number:
	# source ids collide between TileSets (the ground set runs 0-7, walls 0-1, trees
	# 0), so a stale pick list hands over an id whose name this layer's TileSet has
	# no way to report correctly, and labelling it from the layer's own set would
	# blame a tile set the tile never came from.
	var own_label := source_label(layer.tile_set, own)
	if own < 0:
		return ("REFUSED: layer '%s' has no tile set it is named after, so it paints nothing; "
				+ "its TileSet offers %s.") % [layer.name, _quoted_join(tile_set_names(layer.tile_set))]
	var own_phrase = ("'%s' (source %d)" % [own_label, own]) if own_label != "" \
			else ("source %d" % own)
	return ("REFUSED: layer '%s' paints only the tile set it is named after — %s — "
			+ "and the tile the picker is holding is source %d of the tile set it last listed.") % [
			layer.name, own_phrase, source_id]


# Say out loud when a selected layer's tile picker is EMPTY because nothing in
# its TileSet is named after it. "no tiles" in a dropdown is otherwise a silent
# control (the same reasoning that made move_refusal_note explain a greyed
# Move button). "" when the layer has a palette or keeps its whole TileSet.
static func palette_refusal_note(map_root: Node, layer: TileMapLayer, kind: String) -> String:
	if layer == null:
		return ""
	if layer.tile_set == null:
		# A different "no tiles", and the difference matters: there is no TileSet to
		# name anything after, so renaming the layer cannot help — its TileSet
		# property has to be set, or the layer removed. (Painting it is harmless
		# either way: a layer with no TileSet has no cell size, and both editors bail
		# on that before any stroke.)
		return ("Layer '%s' has no TileSet at all, so it has no tiles to paint with; "
				+ "give it a TileSet or remove the layer.") % layer.name
	var info := layer_palette(map_root, layer, kind)
	if info.is_empty() or int(info["source_id"]) >= 0:
		return ""
	return ("Layer '%s' has no tile set it is named after, so it has no tiles to paint with; "
			+ "rename it to one of: %s.") % [layer.name, _quoted_join(info["offered"])]


static func _normalize_name(value: String) -> String:
	return " ".join(_name_parts(value))


# A name as an author would have to type it: lowercase, '_' as a space, no runs
# of spaces, word order KEPT — that is what the exact tier compares.
static func _name_parts(value: String) -> PackedStringArray:
	var words := PackedStringArray(value.replace("_", " ").strip_edges().to_lower().split(" "))
	var kept := PackedStringArray()
	for word in words:
		if word != "":
			kept.append(word)
	return kept


# The same name as a SET of words, for the tier that must not care about order:
# the shipping TileSet calls its dark-grass source 'Dark Grass' while all three
# shipping maps and the scaffold call the layer 'Grass Dark'.
static func _name_words(value: String) -> PackedStringArray:
	var words := _name_parts(value)
	words.sort()
	return words


static func _quoted_join(values) -> String:
	var parts := PackedStringArray()
	for value in values:
		parts.append("'%s'" % String(value))
	return ", ".join(parts)


static func _source_tile_count(tile_set: TileSet, source_id: int) -> int:
	if tile_set == null or not tile_set.has_source(source_id):
		return 0
	var source = tile_set.get_source(source_id)
	if not (source is TileSetAtlasSource):
		return 0
	return source.get_tiles_count()


# A cell's full paint state, for stroke undo (restore_cell_state).
static func get_cell_state(layer: TileMapLayer, coords: Vector2i) -> Dictionary:
	return {
		"present": layer.get_cell_source_id(coords) != -1,
		"source_id": layer.get_cell_source_id(coords),
		"atlas_coords": layer.get_cell_atlas_coords(coords),
		"alternative_tile": layer.get_cell_alternative_tile(coords),
	}


static func restore_cell_state(layer: TileMapLayer, coords: Vector2i, state: Dictionary) -> void:
	if state.get("present", false):
		layer.set_cell(coords, state.get("source_id", -1), state.get("atlas_coords", Vector2i(-1, -1)),
				state.get("alternative_tile", 0))
	else:
		layer.erase_cell(coords)


# Paint/erase cells AND their mirrored twins (explicit mirroring — the plugin
# does not rely on the changed-snapshot mirror while it paints; if the layer
# also carries the ported mirror_tiles.gd, its deferred sync becomes a no-op
# because the twins are already in place).
static func paint_cells(layer: TileMapLayer, cells: Array[Vector2i], source_id: int,
		atlas_coords: Vector2i, alternative_tile: int) -> void:
	var cell_size := cell_size_of(layer)
	var mirror_size := mirror_size_for(layer)
	for coords in cells:
		layer.set_cell(coords, source_id, atlas_coords, alternative_tile)
		var mirrored := mirrored_cell(coords, cell_size, mirror_size)
		if mirrored != coords:
			layer.set_cell(mirrored, source_id, atlas_coords, alternative_tile)


static func erase_cells(layer: TileMapLayer, cells: Array[Vector2i]) -> void:
	var cell_size := cell_size_of(layer)
	var mirror_size := mirror_size_for(layer)
	for coords in cells:
		layer.erase_cell(coords)
		var mirrored := mirrored_cell(coords, cell_size, mirror_size)
		if mirrored != coords:
			layer.erase_cell(mirrored)
