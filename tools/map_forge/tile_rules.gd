extends RefCounted

# =============================================================================
# Tile rules (tools/map_forge/tile_rules.gd) — the shipping maps' tile grammar
# =============================================================================
# A generated map only looks like a hand-made one if each painted cell gets the
# same KIND of tile the author would have picked there. The shipping maps'
# ground layers are autotiling sets (one terrain per atlas source, peering bits
# inside that terrain), so the tile an editor lands on a cell is decided by
# which of that cell's neighbours the SAME layer already covers.
#
# This file reads that decision out of the shipping maps instead of inventing
# one: for every painted cell it builds the neighbour mask of its layer
# (8-bit Moore, and the 4-orthogonal version) and records which atlas
# coordinates the maps actually use for that mask. `pick()` then answers the
# same question for a new map. When a mask has several near-equally-used
# variants (the ground fills are used ~evenly, which is what makes a big field
# look hand-touched rather than stamped) the variant is chosen from the seeded
# rng, so a map is deterministic across runs but not mechanically uniform.
#
# Editor-free (RefCounted) and deterministic, so tests/unit/test_map_forge.gd
# can assert it without a GUI.
# =============================================================================

const TileBrush := preload("res://addons/map_editor/tile_brush_logic.gd")

# The maps the grammar is learned from: the shipping maps are the style.
const SOURCE_MAPS: PackedStringArray = [
	"res://map/maps/one_lane_map.tscn",
	"res://map/maps/three_lane_map.tscn",
]

# Moore neighbourhood bits: bit 0 = N, then clockwise from there.
const NEIGHBOURS: Array[Vector2i] = [
	Vector2i(0, -1), Vector2i(1, -1), Vector2i(1, 0), Vector2i(1, 1),
	Vector2i(0, 1), Vector2i(-1, 1), Vector2i(-1, 0), Vector2i(-1, -1),
]

# How close in use a variant has to be to the mask's most-used tile to stay in
# the random-variant pool. 0.5 keeps the four plain ground fills together while
# dropping the one-off tiles an author placed by hand.
const VARIANT_POOL_RATIO := 0.5


# { layer name: { source_id: { "moore": {mask: entry}, "orth": {mask: entry} } } }
# entry = { "total": int, "counts": {atlas coords: int}, "ranked": [atlas coords] }
static func learn(map_paths: PackedStringArray = SOURCE_MAPS) -> Dictionary:
	var rules: Dictionary = {}
	for map_path in map_paths:
		var packed: PackedScene = load(map_path) as PackedScene
		if packed == null:
			continue
		var map: Node = packed.instantiate()
		for entry in TileBrush.paintable_layers(map):
			var layer: TileMapLayer = map.get_node_or_null(String(entry["path"])) as TileMapLayer
			if layer == null or layer.tile_set == null:
				continue
			_learn_layer(rules, String(entry["name"]), layer)
		map.free()
	# Drop the learned answers that only ever appear once: a single hand-placed
	# tile is not a rule, and keeping it lets one stray tile decide a whole region.
	for layer_name in rules:
		for source_id in rules[layer_name]:
			for table_key in ["moore", "orth"]:
				var table: Dictionary = rules[layer_name][source_id][table_key]
				var mask_keys: Array = table.keys()
				for mask in mask_keys:
					if int(table[mask]["total"]) < 2:
						table.erase(mask)
	return rules


static func _learn_layer(rules: Dictionary, layer_name: String, layer: TileMapLayer) -> void:
	var occupied: Dictionary = {}
	for coords in layer.get_used_cells():
		occupied[coords] = true
	for coords in occupied:
		var source_id: int = layer.get_cell_source_id(coords)
		if source_id < 0:
			continue
		var atlas: Vector2i = layer.get_cell_atlas_coords(coords)
		var alt: int = layer.get_cell_alternative_tile(coords)
		if alt != 0:
			# Flipped placements are the author nudging a variant; they are not a
			# mask rule, and re-emitting a flip would fight the mask choice.
			continue
		var layer_rules: Dictionary = rules.get(layer_name, {})
		var source_rules: Dictionary = layer_rules.get(source_id, {
			"moore": {}, "orth": {},
		})
		_record(source_rules["moore"], _mask(coords, occupied, 8), atlas)
		_record(source_rules["orth"], _mask(coords, occupied, 4), atlas)
		layer_rules[source_id] = source_rules
		rules[layer_name] = layer_rules


static func _record(table: Dictionary, mask: int, atlas: Vector2i) -> void:
	var entry: Dictionary = table.get(mask, {"total": 0, "counts": {}})
	entry["total"] = int(entry["total"]) + 1
	var counts: Dictionary = entry["counts"]
	counts[atlas] = int(counts.get(atlas, 0)) + 1
	entry["counts"] = counts
	table[mask] = entry


static func _mask(coords: Vector2i, occupied: Dictionary, width: int) -> int:
	var mask := 0
	var step := 1 if width == 8 else 2
	var index := 0
	for i in NEIGHBOURS.size():
		if width == 4 and i % 2 == 1:
			continue
		if occupied.has(coords + NEIGHBOURS[i]):
			mask |= (1 << index)
		index += 1
	return mask


# The tile to paint: { "source_id": int, "atlas": Vector2i, "found": bool }.
# `mask_widest_first` mirrors how the maps were painted: the exact 8-neighbour
# situation when the maps saw it, else the 4-orthogonal shape, else the layer's
# most-used tile (the fill), so an unseen shape still paints something honest.
static func pick(rules: Dictionary, layer_name: String, source_id: int,
		coords: Vector2i, occupied: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var layer_rules: Dictionary = rules.get(layer_name, {})
	var source_rules: Dictionary = layer_rules.get(source_id, {})
	var moore_mask := _mask(coords, occupied, 8)
	var entry: Dictionary = source_rules.get("moore", {}).get(moore_mask, {})
	var tier := "exact"
	if entry.is_empty():
		var orth := _mask(coords, occupied, 4)
		entry = source_rules.get("orth", {}).get(orth, {})
		tier = "orth"
	if entry.is_empty():
		entry = _fill_entry(source_rules)
		tier = "fill"
	if entry.is_empty():
		return {"source_id": source_id, "atlas": Vector2i.ZERO, "found": false, "tier": "none"}
	return {"source_id": source_id, "atlas": _variant(entry, rng), "found": true, "tier": tier}


# Which source a layer actually paints with, read off the maps instead of off a
# name: `named_tile_source_id` matches a LAYER name to a TILESET source name, and
# the shipping ground TileSet names only some of its sources (brick_old,
# brick_square, mud and water are named by their texture file, not by the layer).
# The dominant source is what a layer was painted with, so it needs no naming
# agreement at all, and it is the answer a test can assert.
static func dominant_source_id(rules: Dictionary, layer_name: String) -> int:
	var weights := source_weights(rules, layer_name)
	if weights.is_empty():
		return -1
	return int(weights[0]["source_id"])


# Every source the maps paint on this layer, most-used first, as
# { "source_id": int, "total": int }. Walls uses two (its blue and red texture),
# the ground layers use one each, and the Trees layer uses all eighteen of its
# single-tile species sources — which is why a tree layer cannot be painted from
# a name at all and the forge picks a source per cell from this table instead.
static func source_weights(rules: Dictionary, layer_name: String) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var layer_rules: Dictionary = rules.get(layer_name, {})
	for source_id in layer_rules:
		var total := 0
		for table_key in ["moore", "orth"]:
			var table: Dictionary = layer_rules[source_id].get(table_key, {})
			for mask in table:
				total += int(table[mask]["total"])
		out.append({"source_id": int(source_id), "total": total})
	out.sort_custom(func(a, b): return int(a["total"]) > int(b["total"]))
	return out


# The layer's most-used tile overall — the plain fill of that texture.
static func _fill_entry(source_rules: Dictionary) -> Dictionary:
	var best: Dictionary = {}
	var best_total := -1
	for table_key in ["moore", "orth"]:
		var table: Dictionary = source_rules.get(table_key, {})
		for mask in table:
			var entry: Dictionary = table[mask]
			if int(entry["total"]) > best_total:
				best_total = int(entry["total"])
				best = entry
	return best


static func _variant(entry: Dictionary, rng: RandomNumberGenerator) -> Vector2i:
	var counts: Dictionary = entry["counts"]
	var ranked: Array = _ranked(entry)
	if ranked.size() == 1:
		return ranked[0]
	var top := int(counts[ranked[0]])
	var pool: Array = []
	for coords in ranked:
		if int(counts[coords]) >= int(float(top) * VARIANT_POOL_RATIO):
			pool.append(coords)
		if pool.size() >= 4:
			break
	return pool[rng.randi_range(0, pool.size() - 1)]


static func _ranked(entry: Dictionary) -> Array:
	var counts: Dictionary = entry["counts"]
	var coords: Array = counts.keys()
	coords.sort_custom(func(a, b): return int(counts[a]) > int(counts[b]))
	return coords


# A human-readable dump of what was learned (used by --rules and by the forge
# before it paints, so a surprising grammar is visible instead of invisible).
static func describe(rules: Dictionary, limit: int = 10) -> String:
	var lines: PackedStringArray = []
	var layer_names: Array = rules.keys()
	layer_names.sort()
	for layer_name in layer_names:
		var source_ids: Array = rules[layer_name].keys()
		source_ids.sort()
		for source_id in source_ids:
			var moore: Dictionary = rules[layer_name][source_id]["moore"]
			var orth: Dictionary = rules[layer_name][source_id]["orth"]
			var cells := 0
			for mask in moore:
				cells += int(moore[mask]["total"])
			lines.append("%s src%-3d moore_masks=%-4d orth_masks=%-4d cells=%d" % [
					layer_name, source_id, moore.size(), orth.size(), cells])
			var masks: Array = moore.keys()
			masks.sort_custom(func(a, b): return int(moore[a]["total"]) > int(moore[b]["total"]))
			for i in mini(limit, masks.size()):
				var mask := int(masks[i])
				var entry: Dictionary = moore[mask]
				lines.append("   mask %s (%s) -> %s  used %d" % [
						_mask_text(mask, 8), _mask_bits(mask, 8),
						_counts_text(entry), int(entry["total"])])
	return "\n".join(lines)


static func _counts_text(entry: Dictionary) -> String:
	var parts: PackedStringArray = []
	for coords in _ranked(entry):
		parts.append("%s x%d" % [coords, int(entry["counts"][coords])])
	return ", ".join(parts)


static func _mask_bits(mask: int, width: int) -> String:
	var bits := ""
	for i in (8 if width == 8 else 4):
		var step := 1 if width == 8 else 2
		bits += "1" if mask & (1 << i) else "0"
		if width == 4:
			bits += " "
	return bits


static func _mask_text(mask: int, width: int) -> String:
	if width == 8:
		var names: PackedStringArray = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
		var parts: PackedStringArray = []
		for i in names.size():
			if mask & (1 << i):
				parts.append(names[i])
		return "|".join(parts) if not parts.is_empty() else "isolated"
	var names4: PackedStringArray = ["N", "E", "S", "W"]
	var parts4: PackedStringArray = []
	for i in names4.size():
		if mask & (1 << i):
			parts4.append(names4[i])
	return "|".join(parts4) if not parts4.is_empty() else "isolated"
