extends Node


# self = game.test

var game:Node

@export var debug = 0


@export var unit = 0
@export var stress = 0
@export var leaders = 0


#@onready var walls = get_node("tiles/walls/Walls")
#@onready var trees = get_node("tiles/trees/Trees")
#@onready var fog = get_node("fog")

@export var size := Vector2(512, 512)
var mid := Vector2(size.x/2, size.y/2)

@export var tile_size = 64
var half_tile_size = tile_size / 2

@export var neutrals = []

@export var fog_of_war:bool = true

@export var camera_limit = Vector2(225,225)
@export var zoom_limit:Vector2 = Vector2(0.5,2)

var unit_container:Node2D
var block_container:Node2D
var projectile_container:Node2D


func _ready():
	game = get_tree().get_current_scene()
	# Smoke/perf mode must be enabled before game._ready() reads `debug`
	# (children ready before parents, so setting it here synchronously is safe).
	if "--smoke" in OS.get_cmdline_user_args() or "--perf" in OS.get_cmdline_user_args():
		debug = 1
		unit = 1  # spawn the debug scenario (leader + pawn) — export flags default to 0
	await get_tree().process_frame # wait for idle frame
	if "--smoke" in OS.get_cmdline_user_args():
		add_child(load("res://tests/smoke/smoke_runner.gd").new())
	elif "--perf" in OS.get_cmdline_user_args():
		# Dev diagnostic: samples engine counters while the game runs. Run
		# with: godot --headless --path . res://game.tscn -- --perf
		add_child(load("res://tests/perf_monitor.gd").new())
	if "--freeze-report" in OS.get_cmdline_user_args():
		# Opt-in freeze diagnostic for normal play (does NOT force debug, so
		# the menu flow runs): godot --path . -- --freeze-report
		add_child(load("res://tests/freeze_report.gd").new())


func start():
	if debug:
		# "match" mode skips the campaign intro dialog, which pauses the tree
		# until clicked — that would freeze headless smoke runs.
		WorldState.set_state("game_mode", "match")
		WorldState.set_state("player_team", "blue")
		# Smoke/perf runs on the REAL map so lane-pathing (WalkLane) is
		# exercised and wave spawns behave; debug_map has no lanes node and
		# no fog, so the map-ready chain would stall there.
		if "--smoke" in OS.get_cmdline_user_args() or "--perf" in OS.get_cmdline_user_args():
			# The default stays the shipping map so the suite's smoke and golden replay
			# measure the same thing they always measured. `--smoke-map=NAME` points the
			# same 300-tick boot at any scene in map/maps/, which is how a generated map
			# gets proven to play rather than merely to validate.
			game.map_manager.current_map = _smoke_map()
		else:
			game.map_manager.current_map = "debug_map"
		game.start()

# Which scene in map/maps/ a smoke or perf boot plays. Bare name, the same form
# map_manager.current_map takes anywhere else.
static func _smoke_map() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--smoke-map="):
			return arg.trim_prefix("--smoke-map=")
	return "three_lane_map"

func spawn_unit():
	if stress: spawn_random_units()
	elif leaders: spawn_leaders()
	elif unit:
		if "--perf" in OS.get_cmdline_user_args():
			# Perf runs must exercise the REAL wave economy (recurring lane
			# waves, deaths, cemetery recycling) — the debug branch below
			# skips spawn_group_cycle/leaders by design.
			game.spawn.leaders()
			game.spawn.spawn_group_cycle()
		# TEST LEADER — spawned far from the pawn on the real (three-lane) map:
		# with an enemy that far away, the AI must move (pursue or lane-walk)
		# to engage, which is exactly what the boot smoke asserts.
		var leader = game.spawn.create(game.spawn.leader_scene("arthur"), "mid", "blue", "Vector2", Vector2(200, 200))
		#leader.attacks = false
		leader.current_path = []
		# Smoke asserts nothing dies mid-run, so its scenario inflates HP;
		# perf runs keep natural HP so combat deaths occur and accumulate.
		if "--smoke" in OS.get_cmdline_user_args():
			leader.hp = 10000
			leader.current_hp = 10000
		WorldState.set_state("player_leaders_names", [leader.name])
		WorldState.set_state("player_leaders", [leader]);
		WorldState.set_state("player_team", "blue")
		WorldState.set_state("enemy_leaders_names", [])
		WorldState.set_state("enemy_leaders", []);
		WorldState.set_state("enemy_team", "red")
		game.map_manager.setup_leaders([leader], [])
		
		# TEST PAWN — opposite corner from the leader.
		var pawn = game.spawn.create(game.spawn.pawn_scene("infantry"), "mid", "red", "Vector2", Vector2(850, 850))
		if "--smoke" in OS.get_cmdline_user_args():
			pawn.hp = 10000
			pawn.current_hp = 10000
#		pawn.moves = false
		
		# TEST LUMBERJACK
		var map = WorldState.get_state("map")
		var blacksmith = map.get_node_or_null("buildings/blue/blacksmith")
		if blacksmith:
			game.spawn.lumberjack_hire(blacksmith, WorldState.get_state("player_team"))



func spawn_random_units():
	game.rng.randomize()
	var n = 100-26
	for x in range(1, n+1):
		await get_tree().create_timer(x/n).timeout
		var t = "blue" if randf() > 0.5 else "red"
		game.spawn.create(game.spawn.pawn_scene("infantry"), "top", t, "random_map", Vector2.ZERO)


func unit_wait_end(unit1):
	if stress:
		var o = WorldState.get_state("map").size
		var d = Vector2(randf()*o.x,randf()*o.y)
		if unit1.agent.has_action_function("point"): unit1.agent.get_current_action().point(unit1, d)


func respawn(unit1):
	if stress and unit1.type != "building":
		await get_tree().create_timer(1).timeout
		unit1.reset_unit()
		game.spawn.spawn_unit(unit1, "mid", unit1.team, "random_map", Vector2.ZERO)


func spawn_leaders():
	var all_leaders = [
		"arthur", 
		"bokuden", 
		"hongi", 
		"joan", 
		"lorne", 
		"nagato", 
		"osman", 
		"raja", 
		"robin", 
		"rollo", 
		"sida", 
		"takoda", 
		"tomyris" 
	]
	var y = 10
	for leader in all_leaders:
		game.spawn.create(game.spawn.leader_scene(leader), "mid", "blue", "Vector2", Vector2(100,y))
		game.spawn.create(game.spawn.leader_scene(leader), "mid", "red", "Vector2", Vector2(330,y))
		y += 60
