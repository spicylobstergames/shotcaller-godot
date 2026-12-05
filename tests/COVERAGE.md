# Test Coverage

**29 test classes**, **413 assertions**, **0 script errors** — all passing.
(The exact count is pinned in `tests/run_suite.sh` as `EXPECTED_UNIT_TESTS`;
bump it whenever you add tests.)

```
./tests/run_suite.sh
→ [1/3] TESTS_COMPLETE: passed=348 failed=0
→ [1/3] All 348 tests passed.
→ [2/3] SMOKE_RESULT: frames=300 units=127 leaders=1 moved=3 pathed_moved=2
→ [3/3] GOLDEN_OK: 3 checkpoints identical
→ SUITE GREEN: unit tests, boot smoke, golden replay, zero script errors
```

## Port status (post-restructure)

The full CI-verified suite has been ported onto upstream main after the GOAP
restructure (`Orders` panel removed, `ChooseTarget`/`ChooseTactics` split,
global `Navigation`, `wait_out` deleted, contract defaults flipped). Every
suite was re-pointed at the current API; two removed subsystems were
re-targeted to their successors; the golden replay was re-recorded. See
DECISIONS.md D12 for the port decisions and COVERAGE "Known bugs" for the
production regressions the port caught.

## The suite has three layers

### 1. Unit + integration suite (`res://tests/test_runner.tscn`, ~1s)

Fast, deterministic checks against production classes. Mocks are only ever
used for Godot nodes/autoloads — never for game logic.

### 2. Boot smoke test (`tests/smoke/smoke_runner.gd`, ~5s)

Boots the **real game** (`game.tscn`) headless via the existing debug harness
(`tests/debug_map.gd`), on the real three-lane map, runs 300 simulation ticks,
and asserts the game actually plays: units spawn, at least one unit moves,
nothing is freed mid-run. The debug scenario spawns the leader and test pawn
far apart on purpose, so the AI has to move (pursue or lane-walk) to engage.
Run it directly with:

```
godot --headless --path . res://game.tscn -- --smoke --smoke-ticks=300
```

### 3. Golden replay (tests/golden/)

A **deterministic checkpointed end-state check** of the real game — NOT a
per-frame replay. Seeded RNG (`seed(20240101)`) + `--fixed-fps 60` + skipping
`game.rng.randomize()` (`--golden`) make 300 simulation frames reproducible;
the runner serializes game state at frames 100/200/300 and compares against
the committed snapshot (`tests/golden/replay_300.txt`).

The committed snapshot was **re-recorded on the post-restructure base** — the
pre-restructure checkpoints pinned deleted behavior (DECISIONS.md D11/D12).
If it fails: fix the regression, or — if the behavior change is intended —
re-record with `--golden-update` and say why in the commit.

### The script-error budget

`run_suite.sh` fails on **any** `SCRIPT ERROR` line in any run's output —
even when all assertions pass. Script errors can silently swallow assertions
(a failing expression aborts the statement containing it), so a
"passing" suite with script errors is lying. The budget makes that impossible
to miss.

### Tamper-evidence

The runner cannot *accidentally* produce a green result:
- `run_tests.gd` must emit `TESTS_COMPLETE: passed=N failed=0`, and `N` must
  equal `EXPECTED_UNIT_TESTS` **pinned in run_suite.sh** (a different file).
  A crashed, hung, or accidentally-bypassed runner fails loudly, as does
  accidental test-count drift.
- All Godot invocations run under a per-step timeout — a hung runner fails
  instead of hanging CI.
- The boot smoke asserts behavior (units exist, something moves, nothing is
  freed mid-run), and the golden replay pins the full game state, so a
  broken simulation fails even with zero assertion errors.

Honest limit: a *deliberate* forger can edit the reporter itself to print a
fake token — self-reporting cannot exclude that, only make it conscious
(the pin is in a second file, so drift/bypass is caught, not forgery).

## Test classes

| Test File | Coverage Target | Kind |
|-----------|----------------|------|
| `test_script_parse.gd` | Every `.gd` file compiles | Smoke |
| `test_scene_instantiate.gd` | Every `.tscn` loads + instantiates | Smoke |
| `test_helpers.gd` | Shared helpers are load-bearing (snapshot/mock-goal self-tests) | Unit |
| `test_planner.gd` | Planner mechanics (cost ordering, precondition chains, dead ends) via contract doubles | Unit |
| `test_planner_real_actions.gd` | Planner + real 18-action registry + real goals (contract drift) | Integration |
| `test_agent_signals.gd` | Real `Agent`: goal/plan/action signal wiring and lifecycle | Unit |
| `test_agent_target.gd` | ChooseTarget.set_target sync (unit target, hunting, attack-count reset, modifier cleanup) | Unit |
| `test_agent_tactic.gd` | Tactic speed bonuses, Recover.should_retreat thresholds, Recover's planner-fact maintenance (ready_to_fight/is_retreating) | Unit |
| `test_action_lifecycles.gd` | Action lifecycle semantics through the REAL Agent (plan replacement, signal-driven entry, multi-tick completion) | Unit |
| `test_goal_interactions.gd` | Goal selection contract: tie-breaking, no-valid-goals, is_valid side effects, priority changes | Unit |
| `test_goap_integration.gd` | Real Agent + real planner path: goal selection → plan install → follow → completion | Integration |
| `test_modifiers.gd` | `skills/modifiers.gd` public methods (null-safe lookups) | Unit |
| `test_passive_skills.gd` | `hit_modifiers` combat resolution (dodge/stun/crit/cleave/pierce/bleed/agile/counter, deterministic via skill injection) + get_value | Unit |
| `test_spawns.gd` | `map/spawns.gd` camp_hire pooled-gold semantics, cemetery, lane tactics | Unit |
| `test_mirror_tiles.gd` | `map/tool/mirror_tiles.gd` — real `_get_mirrored_coords`/`_get_changed_cells` | Unit |
| `test_collisions.gd` | Quadtree + geometry helpers | Unit |
| `test_movement.gd` | MoveAction.step clamping, move() gates (moves/is_stunned), soft-repulsion blocking, crowded-blocking forward-progress floor, perform() advancing the plan after arrival | Unit |
| `test_navigation.gd` | Jump-point pathfinder (routes, walls, sealed maps) + NavigateAction→Navigation dispatch | Unit |
| `test_arrive_at_destination.gd` | Arrival goal contract (PINNED: self-activation disabled; see Known bugs) | Unit |
| `test_order_action.gd` | OrderAction completion/cancellation semantics (cancellation driven through the real Agent) | Unit |
| `test_world_state_timers.gd` | WorldState timer setup idempotency (double-start, teardown, second_elapsed relay) | Unit |
| `test_attack_priorities.gd` | ChooseTarget proximity targeting (can_hit filter, closest wins, range checks) | Unit |
| `test_attack_lifecycle.gd` | Post-kill replan (no empty-plan freeze), AttackEnemy dead-branch fact cleanup, ranged hit direction (victim, not shooter), corpse-target release, untargetable-enemy goal refusal, pursuit stepping, lane-route resume from nearest waypoint, stale walking-fact reset, FriendsSafe stale fact, out-of-sight target release, zeroed-destiny re-pop, blocked-tile pursue fallback | Unit |
| `test_arrival_dispatch.gd` | Arrival is a GOAP state transition, not a signal (source lint: no `unit_arrived` wiring, no `on_arrive` hooks); final-arrival-only effects for ReturnLumber/Retreat/Hide/GetLumber/Order; WalkLane write-once regression; `ReturnLumber.enter` routes to `deliver_position` | Unit |
| `test_agent_history.gd` | Per-agent execution history: recording points, ring-buffer bound, per-agent isolation, reset contract, movement/arrival sub-events | Unit |
| `test_state_keys.gd` | Every GOAP state key is documented in `world-state.md`; every required fact has a producer (effects or `*_state()`) | Lint |
| `test_goap_contract_lint.gd` | GOAP-GUIDE banners, registry contract integrity, the exact service-action set, goal desired-fact satisfiability | Lint |
| `test_goap_index.gd` | `docs/ai/goap-index.md` matches the GOAP-GUIDE banners | Lint |
| `test_sight_radius.gd` | Sight is distance-filtered (no phantom targets beyond vision) | Unit |
| `test_map_store.gd` | Runtime map store: save/load roundtrip, owner preservation, name sanitization, user:// listing/deletion, listing-integrity guard (a foreign-directory listing cannot read as map names), and that a ground-layer REORDER survives the roundtrip (`tiles/ground`'s child order is the map's draw order and `PackedScene` saves it: walls still follows every ground layer, trees still last), and that EVERY ground layer still resolves its own tile set after the roundtrip (D20: the name -> atlas-source mapping reads the SAVED TileSet's `resource_name` and its texture's res:// path, so a save that dropped either would reopen the map with empty pickers); the check demands EXACTLY ONE distinct source per ground layer and eight DIFFERENT ones across the eight layers, so a listing that came back whole would fail it | Unit |
| `test_map_editor.gd` | Editor-free plugin logic: scaffold builds a contract-satisfying tree (root script, fog, shared TileSets, empty starting paint, the one `mid` lane, both team directories, neutrals + `closest_tree`), its **tiles/ground holds one TileMapLayer per ground texture** — the eight names/order the shipping maps use, all sharing the ONE ground TileSet (`get_source_count() > 1`, so it is not a per-layer stub), the `Water` layer translucent like the shipping maps', and the whole set compared against `one_lane_map.tscn` — its buildings carry their TEAM COLOR (`sprites/body` animation swap; every wanted animation really exists in its SpriteFrames; expectations checked against `one_lane_map.tscn`), save/load roundtrip through `ResourceSaver` (instance internals keep their owner; `team` survives while a sprite override inside an instance does not — the limitation D18 re-derives colors from), the validator accepts all three shipping maps with zero errors, accepts a REORDERED/RENAMED `tiles/ground` (the author's own arrangement, as long as the base `Ground` survives) and rejects a non-TileMapLayer sitting in `tiles/ground`, and each other contract break it claims to catch reports an error or warning | Unit |
| `test_tile_brush_logic.gd` | `tile_brush_logic.gd` (this file had no row here until the ground-layer rework): layer DISCOVERY (`paintable_layers` = `tiles/ground`'s TileMapLayer children in tree order, then walls, then trees, each with path + kind; `layer_for_path` refuses a non-TileMapLayer and the container itself; `layer_index`), the REORDER maths (`layer_move_target` / `move_layer`: both ends refuse, walls and trees refuse, an unknown path refuses, the neighbour-index destination — not own index ± 1 — when a stray non-layer sits in the container, and the "move back to the captured original index" undo recipe restores the container exactly), `move_refusal_note` (the reason a greyed Move button is greyed: either end of the ground run, either contract layer, an unknown path, a map with a single ground layer, kind not name), the walls cell-size guard **including that it is about the walls LAYER** — a stale `ground` kind or an unresolved kind cannot smuggle a stroke past it, while the real ground layers stay unguarded even when walls is broken — click math, paint blocks, mirror twins, TileSet listing, paint/erase/restore. **Pinned Godot 4.7 facts:** the accessor is `Node.get_index()`; `get_index_in_parent()` does not exist in this build (`has_method` false), and calling it is LOUD — a `SCRIPT ERROR` that aborts the function, so its caller gets the default `0`, and a `0` given to `move_child` means "move to the top". `int(null)` is likewise a `SCRIPT ERROR` ("Nonexistent 'int' constructor"), not a `0` — both probed on 4.7.2. Also pinned: `Node.child_order_changed` is a real SIGNAL (no `tree_order_changed` exists), and it fires on `move_child` in both directions and on `remove_child`, with the new child order already visible inside the handler — the hook the editor-only dock follows an editor-side Ctrl+Z with, plus the **one-tile-set-per-layer rule** (D20): `named_tile_source_id` measured against the REAL shipping TileSet (all eight layer names, the reversed `Dark Grass`, the four sources nobody named matching by texture file name, case, `_`, and that `Ground` and `Grass` share grass.png so a NAME must win before a TEXTURE or the base layer lands on the autotiling set); `list_layer_tiles` returns one tile set for a ground layer and the whole TileSet for the two contract layers (Walls' sources ARE the teams); `keeps_whole_tile_set` decides from THE TREE, so a tiles/ground layer merely NAMED `Walls` stays restricted and a stale `walls` kind cannot open a ground layer's palette; `tile_refusal_note` (own set allowed, a foreign set refused in words that reports an unidentified tile by SOURCE ID and never names a tile set it cannot see — source ids collide between TileSets, so the old wording blamed 'Ground' for a tile that was 'Wall Blue', erase never refused, no `map_root` does not mute it) and `palette_refusal_note` (an unmatched layer names the tile sets it could be renamed to, while a layer with NO TileSet is told that instead because renaming it could not help); the tier ORDER pinned both ways (a name before a texture, an exact name before the same words reordered even when the reordered source is listed FIRST) with tier 3 measured on a REAL res:// texture because every fixture in this file uses PlaceholderTexture2D and has no path to match on. **Pinned Godot 4.7 fact:** `set_cell(coords, -1, Vector2i(-1,-1), 0)` is an ERASE, not a no-op — the reason both editors must bail out loud when their tile pick list is empty (an empty `OptionButton` still reports item 0 selected) instead of deleting ground under a "Paint tiles" undo label | Unit |
| `test_map_editor_tools.gd` | Runtime editor tools driven through the real scene: mode panel (four top-right buttons + keys 1-4, exclusive one-lit buttons, per-mode tool-box visibility, boot Map mode, tool mode drops on map install, re-press/Escape deselect, LineEdit + modifier guards on the digits, no ScrollContainer in the panels — only the log scrolls there, while a picker popup is its own `Window` and scrolls its own overflow (D21), Undo/Redo + log always visible), the Tiles layer picker (dropdown IS the map's layer list in draw order, metadata is the node path, kind reported for the walls guard, Move up/down greyed at both ends of the ground run and on the walls/trees contract layers, AND explained in the log the moment the selection lands — a disabled Godot Button cannot report anything itself, so `move_refusal_note` says why, once per state rather than once per click, and a layer that can move both ways is selected in silence), layer reorder (move swaps the tree order, the moved layer stays selected by PATH, the dropdown is rebuilt from the tree after move/undo/redo, one undo action per move, a refused move changes nothing and logs why, an open stroke is committed before a reorder), kind-scoped right-click drags (Lanes mode drags lane points only, Buildings mode buildings only, picked by their `collisions/select` footprint with a grab offset and a near-miss distance log (D17); snap, one undo step per drag, no-motion grab, overlay follow, eaten-release commit), mode buttons driven through real `Button` presses — a `ButtonGroup` press is a group switch, not a deselect (D16) — building team colors (New map shows red/red/blue/neutral, and an install whose sprites sit at the shipped defaults recolors from each building's saved `team`, D18), and the mirror-paint toggle (stroke twins vs. asymmetric), and the tile-set gate driven through the real editor (D20): entering Tiles mode logs which tile set the selected layer paints; each ground layer's dropdown holds exactly ONE set and the eight layers get eight different ones; Walls keeps both team sources; the layer's own set paints through the click path; a foreign tile that reaches the paint path — a pick list never rebuilt, the documented `OptionButton.select()` quirk — paints nothing, opens no stroke or undo action, and logs the refusal with the rule spelled out WITHOUT naming a tile set it cannot identify (the walls source 'Wall Blue' must never appear in it); and a ground layer named after nothing reads 'no tiles', explains itself once per state, refuses a paint out loud ('No tile selected — the picker has nothing for the …layer') instead of erasing, and is removed cleanly so later tests see the scaffold's own layers; and the tile picker being a preview grid THREE textures wide (D21) — not an OptionButton (whose 4.7.2 `PopupMenu` is one item per row with no column layout at all) but a `PopupPanel` holding a `GridContainer` exactly three 64px previews across, 47 tiles standing 16 rows tall instead of 47, the popup capped to `POPUP_MAX_HEIGHT` with the grid taller than the box it is shown in so a whole atlas scrolls inside it, a cell click reaching the host as `ui.selected_tile()` through the engine's own `toggled` path (`BaseButton` has no `press()` headless), the popup closing on the pick, clicking the already-lit cell re-lighting it instead of leaving the picker holding nothing, `select()` emitting nothing (the same quirk both hosts rebuild their pick lists on), the empty picker saying "no tiles" on its own face, and BOTH editors pinned to the ONE shared control — the dock half through its source, since the dock is never instantiated headless | Unit |

*(golden replay — snapshot file, not a test class; see section above)*

## Rules for new tests (see also tests/README.md)

1. Tests must **fail when production behavior breaks** — never assert what a
   mock does. Before merging a new test, break the production line it guards
   once and watch the test fail.
2. Every bug fix ships with a regression test.
3. The suite must stay green **with zero script errors**. Script errors fail
   CI even when assertions pass.

## Known bugs

Production regressions found by the port and FIXED (each regression-tested):
- `action_contract.is_valid` default was flipped to `false` in the
  restructure, silently unplanning every action without an override — NINE
  production actions (melee_attack, range_attack, hide, taxes, mine, prayer,
  help_friend, return_lumber, conquer) were dead in the planner. Restored
  the documented default (`true`); ChooseTarget remains the documented
  always-false exception via its own override.
- `get_lumber.is_valid` returned null for an unset `is_game_active` key
  (typed `-> bool` null-return, the same bug class the old suite documented
  for `wait_out`); the script error aborted the planner's action loop
  mid-search and broke Recover/NeedSafety planning. Now
  `get_state(key, false)`.
- `spawns.gd camp_hire`: no affordability gate + full per-leader deduction →
  now pooled check + even split (lumberjack_hire convention); gold-less
  leader nodes are skipped instead of crashing.
- `passive_skills.gd`: null-safe leader-table lookups (missing entries
  crashed `get_value`/`hit_modifiers`) and the caller's `counter` flag is
  preserved — resetting it to `true` silently disabled stun/critical/
  cleave/pierce/bleed for `counter=false` callers, including the counter
  branch itself.
- `modifiers.gd get_value/get_velocity`: crashed on units without the
  queried property, unknown modifier names (warned), or a missing agent.
- `ui/minimap.gd`: headless runs stalled forever awaiting
  `RenderingServer.frame_post_draw` (no frames are drawn headless), blocking
  the map-ready chain before any unit spawned → headless mode short-circuits
  to `map_loaded`.
- **Stale-fact planning freeze** (found by live debugging, FIXED): a kill
  recorded by `AttackEnemy.perform` left `enemy_dead: true` in agent state
  with no cleanup on any reachable path (`ChooseTarget.set_target` only
  resets it when a NEW target is set, which can never be planned while the
  fact is stale). `planner._build_plans` treats agent state as already
  satisfied, so the goal's desired state was met with an EMPTY plan;
  `Agent.goap_process` only replans when the goal CHANGES, so the agent held
  `EnemyDefeated` with no actions forever — units stood idle mid-fight and
  buildings froze after their first kill. The dead branch also left
  `enemy_in_attack_range: true` stale, which alone degraded the next plan to
  a bare `[AttackEnemy]` with no target acquisition. Fixed at the documented
  lifecycle points: `EnemyDefeated.is_valid` resets `enemy_dead` every frame
  the goal is valid (as `docs/ai/world-state.md` always claimed), and
  `AttackEnemy`'s dead branches clear `enemy_in_attack_range`. Regression:
  `test_attack_lifecycle.gd` (drives a kill through the real `perform()`,
  then re-plans through the real agent + planner).
- **Inverted ranged hit** (found by live debugging, FIXED, inherited from
  upstream prototype code — oldest commit b0b19c6 already had it):
  `RangeAttack.projectile_loop` called `unit1.take_hit(projectile.target, ...)`
  on the SHOOTER (melee does `unit.target.take_hit(unit)`). Ranged units —
  including every attacking building — damaged themselves per shot and never
  killed the target, so `AttackEnemy` never reached its dead branch and
  buildings sat in `state=attack` until they died to their own shots; the
  misdirected `attacker` also made `projectile_stuck` erase from the
  victim's projectile list, leaking the shooter's in-flight entries forever.
  Fixed to `projectile.target.take_hit(unit1, projectile)` (and the pierce
  branch likewise). Regression: `test_attack_lifecycle.gd` (projectile hit
  direction).
- **Phantom sight** (found by live debugging, FIXED after the stale-fact
  freeze): `Quadtree._get_bodies_in_radius` has no per-body distance test in
  leaf cells — any quadrant the query circle merely overlaps contributes ALL
  of its bodies (sparse areas never split, so early-game cells span hundreds
  of pixels). `Unit.get_units_in_sight` treated the result as authoritative:
  live-measured sight lists contained enemies 300–500px away (vision 280)
  and 735px away (vision 140). After the stale-fact freeze was fixed, this
  became the remaining "stuck after killing" symptom — the killer
  immediately re-acquired a phantom target it could never reach and stood
  locked on it. Fixed at the sight layer: `get_units_in_sight` enforces the
  real vision radius; raw radius queries keep their coarse semantics (every
  other consumer — cleave, pierce, soft-repulsion — re-checks real distance
  on candidates). Regression: `test_sight_radius.gd`.
- **Corpse target hold** (found by live debugging, FIXED): `unit.target` was
  never released when the attack action did not run again after the kill —
  `goap_process` re-selects the goal BEFORE `AttackEnemy.perform` sees the
  corpse, so a goal switch or the target dying later left the reference
  held; the truthy `unit.target` then blocked `WalkLane.is_valid` and
  `ChooseTarget.is_valid` and the unit idled at `goal=null` forever.
  `EnemyDefeated.is_valid` now releases dead/invalid targets during its
  per-frame fact maintenance. Regression: `test_attack_lifecycle.gd`.
- **Untargetable-enemy goal hijack** (found by live debugging, FIXED):
  `EnemyDefeated.is_valid` counted any enemy-shaped unit in sight, but
  churches (`immune = true`) and other immune units can never be hit by
  `ChooseTarget.can_hit`. The priority-6 combat goal therefore permanently
  outranked WalkLane (priority 2) whenever an immune unit — a church on the
  lane — was within vision, and the agent churned plans that never selected
  a target: the unit stood frozen beside the church. The goal now requires
  an actually targetable enemy (`select_target != null`). Regression:
  `test_attack_lifecycle.gd`.
- **Lane route lost after combat** (found by live debugging, FIXED, twice —
  the first attempt over-corrected): combat navigation (`PursueEnemy` →
  `Navigate.move` → `follow_path`) overwrites `unit.current_path` with a
  tile path between arbitrary fight points, and `WalkLane.enter` originally
  kept whatever path was there — units "walked their lane" toward wherever
  the fight happened, or backtracked to the lane's first waypoint. The first
  fix re-derived the route on EVERY entry, which pinned units at the lane
  start instead: `WalkLane.enter` runs on every plan re-install (the `[Move]`
  plan completes each tick), and re-popping the nearest waypoint — which for
  a unit standing on waypoint 0 is waypoint 0 — overwrote the destiny
  `on_arrive` had just advanced. Final behavior: an in-progress route whose
  remaining points all belong to the lane definition is left untouched (the
  `on_arrive` → `Navigate.next` loop drives it); a missing or polluted path
  (tile-path points are not lane waypoints) is re-derived and cut to the
  NEAREST waypoint, with `Navigate.enter` kicked to reset the stale arrived
  fact and start stepping. Regressions: `test_attack_lifecycle.gd`
  (polluted-path re-derivation, in-progress-route untouched).
- **WalkLane frozen on stale walking facts** (found by live debugging,
  FIXED): `has_destiny` is set by `follow_path` and never cleared, so after
  any pursuit or route segment the planner skips Navigate in WalkLane plans
  (`[Move]` alone); and `arrived_at_destination` — documented as "set to
  false when a new path is queued or the goal re-evaluates" — was set true
  by `on_arrive` with an emptied path and never reset. The post-combat
  WalkLane plan then had `Move.perform` return false forever: the unit froze
  at `goal=WalkLane action=Move` with a fresh path it never followed.
  `WalkLane.enter` now re-derives the route AND kicks `Navigate.enter`
  directly (resetting the stale arrived fact and popping the route into
  `current_destiny` + stepping), since the planner runs before goal.enter.
  Regression: `test_attack_lifecycle.gd`.
- **FriendsSafe stale fact** (same class, FIXED preventively): HelpFriend
  writes `friends_safe=true` on completion and only the goal's enter()
  cleared it — but the planner runs BEFORE enter, so the next "ally
  attacked" evaluation saw the desired state as already satisfied and
  planned nothing (unit frozen mid-fight). `FriendsSafe.is_valid` now resets
  the fact while the goal is valid. Regression: `test_attack_lifecycle.gd`.
- **Pursuing a blocked tile froze the unit** (found by live debugging,
  FIXED): `Navigation.setup_pathfind` marks building tiles unwalkable and the
  JPS returns no path INTO them, so `Navigate.move` silently no-oped when a
  unit pursued a tower — `PursueEnemy` looped forever with a zeroed destiny
  (the combat exit's `Move.stop`) and the unit stood frozen next to the
  tower it was supposed to siege. `Navigate.move` now reports the failure,
  and `PursueEnemy`/`AttackEnemy` fall back to walking straight at the
  target (melee closes into attack range and sieges; the pathfinder is
  re-consulted every tick, so pathing resumes automatically if a route
  appears). Regression: `test_attack_lifecycle.gd` (blocked-tile contract +
  pursue fallback).
- **Out-of-sight live target deadlock** (found by live debugging, FIXED):
  a live target was never released when it left the unit's vision — lane
  curves carry units past towers they had targeted, and at the vision
  boundary the truthy `unit.target` blocked both EnemyDefeated (no enemies
  in sight) and WalkLane (target held): permanent `goal=null` deadlock.
  `EnemyDefeated.is_valid` now also releases a live target beyond vision.
  Regression: `test_attack_lifecycle.gd`.
- **Zeroed destiny after combat exit** (found by live debugging, FIXED):
  leaving a combat action zeroes `current_destiny` (`PursueEnemy`/
  `AttackEnemy` exit → `Move.stop`), and `Move.move` accepts a zero destiny
  (`Navigate.move` guards it; `Move.move` did not) — the unit then walked
  toward the map origin. `WalkLane.enter`'s in-progress-route branch now
  re-pops the next waypoint (without re-deriving the route) whenever the
  destiny was zeroed. Regression: `test_attack_lifecycle.gd`.
- **Motionless pursuit** (found by live debugging, FIXED, inherited from
  upstream): pursuit plans (`[ChooseTarget, PursueEnemy, AttackEnemy]`)
  contain no Move action, and only `state == "move"` units are stepped by
  `Collisions` — `Navigate.follow_path` set `current_destiny` without
  setting the state, so a unit with a live target out of attack range stood
  still forever "pursuing" it (the golden replay's leader stood at its spawn
  point for 100 frames). `follow_path` now hands each waypoint to
  `Move.move`, the established stepping driver; waypoint progression still
  flows through the existing `ArriveAtDestination.advance_path` →
  `Navigate.next` machinery. Regression: `test_attack_lifecycle.gd`.

- **Arrival dispatch was never wired, then the wiring itself was replaced**
  (found during the architecture review, FIXED in two steps): originally
  nothing connected `unit_arrived`, so every arrival effect was dead
  (`GetLumber` never set `has_wood`, `Hide` never hid, `Retreat` never
  retreated, `Order` never conquered/prayed). The first fix wired the signal
  exactly once; after PR #239 review that signal dispatch was REPLACED by a
  GOAP state transition: `Collisions` calls
  `ArriveAtDestination.advance_path(unit)` (renamed from `on_arrive`), which
  latches `has_path/has_destiny/arrived_at_destination` on the final arrival,
  and the five actions drive their effects from `perform()` behind latches —
  gated on the FINAL arrival (the old hooks fired on every route waypoint, so
  multi-waypoint deliveries/conquests could fire early). `Recover`'s
  agent-vs-unit delegation was removed (it would have double-advanced the
  path); `ReturnLumber.enter` navigates to `deliver_position`. Regression:
  `tests/unit/test_arrival_dispatch.gd` (source lint + final-arrival pins,
  sabotage-verified). The golden replay was unchanged by both steps — the
  debug smoke scenario does not exercise the lumberjack/hide/retreat hooks.

- **Arrival dispatch permanently disabled `WalkLane`** (found in play after the
  arrival fix, FIXED): wiring `unit_arrived` to `Agent.on_arrive` also made
  `WalkLane.on_arrive` live for the first time. It set
  `lane_route_finished = true` on any empty-path arrival, and that fact is
  write-once (only `change_lane`/`Move.teleport` clear it) and a hard gate in
  `WalkLane.is_valid()`. The first unit to consume its lane therefore lost its
  default goal for good — units fought, killed an enemy, then stood still.
  (Upstream main never hit this because its arrival dispatch was dead; the
  signal fix made it live here first.) Fix: the arrival hook no longer writes
  the fact. Regression:
  `tests/unit/test_arrival_dispatch.gd` ("an arrival must NOT permanently
  disable WalkLane"), which failed with 2 assertions before the fix;
  lane-completion semantics (reset path + fallback behavior) are a separate
  open decision in `plans/E5.md`.

- **Crowded units jittered in place forever** (found with the `--freeze-report`
  census in 90s+ live runs, FIXED): `Move._resolve_blocking` summed
  `diff * 0.05` repulsion from every overlapping neighbour. At lane choke
  points (7–12 overlapping units) the sum exceeded the per-tick step (~0.6px
  at 35px/s), so `resolved_motion` cancelled or reversed and packed units
  froze: `state=move`, a live `WalkLane` plan, a non-zero `current_step`, and
  no movement — i.e. survivors of a lane fight simply stood there. It
  reproduced on upstream main too (17 freeze reports in 170s vs 9 on this
  branch), so it is pre-existing, not an arrival-fix regression. Fix: a
  forward-progress floor in `_resolve_blocking` — repulsion may remove at most
  40% of the intended step along the original direction, while sideways
  deflection is preserved. Regression: `tests/unit/test_movement.gd`
  ("A crowded unit still advances", 1 assertion failing before the fix).
  Validated by the census: 9 → 0 freeze reports in a 170s run (main: 17).
  Golden replay unchanged (the smoke scenario has no crowds).

- **`Move.perform` parked the plan after arrival** (traced from a live "units
  fight, kill, then stand still" report back through history, FIXED): PR #233
  (`73f69c0`) changed `Move.perform` from "always complete" to
  `if arrived_at_destination: return false`. The agent only replans when the
  GOAL changes, so once an arrival set `arrived_at_destination` the plan could
  never complete: the unit sat on a dead `[Move]` plan with its goal frozen —
  no lane walking and no target re-acquisition until some other goal outranked
  it. Fix: restore the pre-#233 contract (`return true`; the step itself is
  driven by `Collisions`). Regression: `tests/unit/test_movement.gd`
  ("Move.perform completes after arrival"), failing before the fix. Golden
  replay unchanged.
- **`Recover` stranded `ready_to_fight` / `is_retreating`** (found by the
  `--freeze-report` census, FIXED): `ready_to_fight` was cleared in
  `Recover.enter()`, which runs AFTER `get_plan()` — so the first low-HP
  evaluation saw the desired state already satisfied and planned nothing,
  while `enter()` still set `is_retreating = true`. Only
  `RetreatAction.exit()` clears `is_retreating`, and it never runs for an
  empty plan, so `WalkLane` (is_retreating gate) and `EnemyDefeated`
  (ready_to_fight gate) stayed blocked and the unit ended at `goal=null`,
  standing still. Fix: maintain both facts in `Recover.is_valid()` before
  planning — the same pattern `EnemyDefeated`/`FriendsSafe` use for
  `enemy_dead`/`friends_safe`. Regression:
  `tests/unit/test_agent_tactic.gd` (3 assertions failing before the fix).
  Census: 1 report → 0 in a 170s run.

DOCUMENTED QUIRKS (pinned, not fixed — a fix must flip the pinning test
deliberately):- `arrive_at_destination.gd is_valid()` hard-returns `false` (activation
  logic commented out in the restructure). Arrival works only because
  `Collisions` calls `is_at_destination`/`advance_path` directly. Pinned by
  `test_arrive_at_destination.gd`; flag for upstream — if the commented-out
  activation is restored, this test flips with it. (The old note about
  `recover.gd` passing the AGENT is historical — that delegation was
  removed.)
- An empty skill dict in the `Skills.leader` table makes `hit_modifiers`
  return null — a latent caller crash. Pinned by
  `test_passive_skills.gd _test_empty_skill_dict_returns_null`
  (production .tres data never produces empty dicts).
- `lumberjack_hire` has no affordability gate — a 0-gold leader is driven
  negative. Pinned by
  `test_spawns.gd _test_lumberjack_hire_has_no_affordability_gate`.

## Known coverage limits

- The headless smoke boots a slightly divergent UI path: minimap skips its
  viewport snapshot (no frames are drawn headless). UI-only tail code is
  therefore not exercised headless.
- The orders/tactics panel's button UI is not unit-tested in isolation: the
  full build (`build_leaders` → tactics buttons) only works inside the live
  game scene. The integration path (map_loaded → setup_leaders →
  build_leaders → leaders_built) IS exercised by every boot-smoke run with
  zero script errors.
- `addons/` (including `addons/gui`) is excluded from the whole-project
  smoke tests: third-party code, not ours to gate.
- The runtime editor's mode panel cannot be clicked with a real mouse headless:
  `push_input` does not toggle a grouped `Button`, so its press route is
  exercised through `Button.set_pressed()` and the "re-click the lit mode to
  deselect" gesture through its engine equivalent `set_pressed(false)`
  (`DECISIONS.md` D16). Pointer feel and panel layout stay manual checks
  (`plans/M6.md`).
- Same class of limit for the Tiles pickers (`plans/M7.md`): `OptionButton.select()`
  does **not** emit `item_selected` on 4.7.2 (probed), so a test that changes a
  selection programmatically must call the rebuild a click would trigger
  (`refresh_tile_picker`) before asserting picker-side state, and the Move
  layer up/down wiring is exercised by emitting the button's `pressed` signal
  directly (which also proves the HOST refuses an illegal move, not just the
  greyed button). The tile picker's grid (D21) sits in the same class: `BaseButton`
  has no `press()` to call headless, so a grid cell is clicked through its engine
  equivalent `set_pressed()`, and `_open_popup()` is called directly to get the
  popup laid out. What stays manual: the dropdown under a live cursor, the
  buttons' enabled state as the author sees it, the three-wide popup under a real
  mouse (scrollbar feel, whether 64px previews read), and the whole Godot dock — it is
  editor-only and never instantiated headless.
- `spawns.gd` floor-split payment can leave a remainder unpaid (cost 3 across
  2 leaders deducts 2 total). Accepted deliberately — identical to the
  pre-existing `lumberjack_hire` convention; the pooled check still gates
  every hire.
- Sabotage verification (breaking a production line and watching the suite
  fail) was performed on the pre-port suite; the ported assertions carry the
  same structure but have not all been re-sabotaged individually.

## Remaining high-priority gaps

1. Per-action simulation checks: each registered action can be planned and
   executed inside the boot smoke scenario.
2. Economy coverage beyond camp_hire (lumber, taxes).
3. Re-sabotage the ported planner/agent assertions against the new base.
