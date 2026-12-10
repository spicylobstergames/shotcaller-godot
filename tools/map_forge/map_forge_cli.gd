extends Node

# =============================================================================
# Map forge CLI (tools/map_forge/map_forge_cli.gd)
# =============================================================================
# The script attached to map_forge.tscn. It only drives map_forge.gd and sets the
# exit code, because the forge itself extends MapScaffold, which is a RefCounted
# and so cannot be a scene script at all.
#
#   ./tools/map_forge/run_map_forge.sh [godot] [--maps one,three|all] [--out DIR]
#
# Exit code 0 = every forged map passed MapValidator and every lane was walkable
# end to end. Non-zero = the report printed problems worth reading.
# =============================================================================

const MapForge := preload("res://tools/map_forge/map_forge.gd")
const LevelLayout := preload("res://tools/map_forge/level_layout.gd")
const TileRules := preload("res://tools/map_forge/tile_rules.gd")


func _ready() -> void:
	var args: PackedStringArray = PackedStringArray(OS.get_cmdline_user_args())
	var wanted := PackedStringArray(["one", "three"])
	var out_dir := MapForge.MAPS_DIR
	var index := 0
	while index < args.size():
		var arg := str(args[index])
		if arg == "--maps" and index + 1 < args.size():
			wanted = PackedStringArray(str(args[index + 1]).split(","))
			index += 2
			continue
		if arg == "--out" and index + 1 < args.size():
			out_dir = str(args[index + 1])
			if not out_dir.ends_with("/"):
				out_dir += "/"
			index += 2
			continue
		if arg == "--rules":
			print(TileRules.describe(TileRules.learn(), 5))
			get_tree().quit(0)
			return
		index += 1

	var failures := 0
	var forged := 0
	for spec in LevelLayout.specs():
		if not _wanted(wanted, str(spec["name"])):
			continue
		var forge := MapForge.new()
		var report: Dictionary = forge.forge(spec, out_dir)
		forged += 1
		if not _plays(report):
			failures += 1

	if forged == 0:
		print("map_forge: no maps matched %s (names: left_right_one_lane_map, left_right_three_lane_map)" \
				% ", ".join(wanted))
		get_tree().quit(2)
		return
	get_tree().quit(1 if failures > 0 else 0)


# A map counts as playable when the validator raised no error AND every lane can be
# walked from its own spawn gate to the enemy gate. A warning (a missing minimap
# sprite, say) does not fail the run; a blocked lane does.
func _plays(report: Dictionary) -> bool:
	if not bool(report["ok"]):
		return false
	for lane in (report["lanes"] as Array):
		if not bool((lane as Dictionary)["reachable"]):
			return false
	return true


static func _wanted(wanted: PackedStringArray, map_name: String) -> bool:
	if wanted.has("all"):
		return true
	if wanted.has("one") or wanted.has("one_lane"):
		if map_name.ends_with("one_lane_map"):
			return true
	if wanted.has("three") or wanted.has("three_lane"):
		if map_name.ends_with("three_lane_map"):
			return true
	return wanted.has(map_name)
