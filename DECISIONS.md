# Decision Log

Design decisions made during development, with rationale. When you hit a
fork in the road, check here first — if the decision is recorded, follow it;
if not, make one, add it here, and say why.

Format: decision / alternatives considered / why.

---

## D1 — Hire payment is collective (pooled check, even split)

**Decision:** `camp_hire` pools gold across the team's leaders for the
affordability check and splits the cost evenly (`floor(cost / leaders)`) —
same convention as the pre-existing `lumberjack_hire`. The floor split can
leave a remainder unpaid (cost 3 across 2 leaders deducts 2); accepted.

**Alternatives:** per-leader full-cost deduction (the original buggy code —
2 leaders with 2 gold each passed a 3-gold check and both went negative);
individual affordability (each leader must afford the full cost — breaks
pooling semantics).

**Why:** consistency with `lumberjack_hire`'s existing convention; the bug
was the check/deduction mismatch, not the pooling idea. Regression-tested in
`test_spawns.gd` (`_test_camp_hire_gold_deduction_semantics`).

## D2 — `lumberjack_hire` has no affordability gate (pinned quirk)

**Decision:** NOT fixed. `lumberjack_hire` deducts unconditionally and can
drive a 0-gold leader negative. Pinned by
`_test_lumberjack_hire_has_no_affordability_gate`; documented in
ARCHITECTURE.md and COVERAGE.md.

**Alternatives:** add the same pooled gate as camp_hire.

**Why not:** that's a gameplay design change (who pays for lumberjacks?),
not a bug fix — it belongs to the project owner. Adding a gate must flip the
pinning test deliberately.

## D3 — Script-error budget counts `SCRIPT ERROR` lines only

**Decision:** the suite fails on any `SCRIPT ERROR` in Godot output; other
`ERROR`/`WARNING` lines (e.g. the intentional "Failed loading resource:
nonexistent_unit.tscn" from negative tests) do not fail it.

**Alternatives:** fail on all ERROR output.

**Why:** script errors can silently swallow assertions (a failing expression
aborts the statement containing it), which makes a "passing" suite lie.
Other engine errors are often intentional probes in negative tests; failing
on them would force suppressing real diagnostics.

## D4 — `advance_with_navigation` is left uncovered by tests

**Decision:** the boot smoke exercises the live movement path
(`MoveAction.calc_step`/`step`). The navigation refinement
(`Unit.advance_with_navigation`) is dormant by default
(`Goap.use_native_pathfinding = false`) and is not smoke-covered; if that
config flips on, add coverage then.

**Alternatives:** enable native pathfinding in the smoke scenario.

**Why:** testing a disabled path adds cost without protecting current
behavior; the config flag is the real decision point.

## D5 — Determinism strategy

**Decision:** two layers. (a) Unit tests avoid RNG entirely where possible —
`hit_modifiers` tests inject skill values 1.0/0.0 through the real
`Skills.leader` seam instead of seeding `randf()` (same branch, deterministic
outcome). (b) The golden replay seeds the global RNG (`seed(20240101)`),
passes `--fixed-fps 60` for constant frame deltas, and skips
`game.rng.randomize()` under `--golden`.

**Alternatives:** seeding-only everywhere (keeps the randf threshold
nondeterministic at boundaries); frame-recording gameplay.

**Why:** injection tests the same production branch without brittleness;
the golden replay needs full-stream determinism and gets it from the
fixed-fps + seed combination.

## D6 — Golden replay update protocol

**Decision:** when the golden comparison fails, the change is either a
regression (fix the code) or an intended behavior change — in which case
re-record with `--golden-update` and state the reason in the commit message.
The golden file (`tests/golden/replay_<frames>.txt`) is committed.

**Why:** the whole value of the replay is that silent divergence is loud.
Silently re-recording would destroy it.

## D7 — `EXPECTED_UNIT_TESTS` exact-count pin

**Decision:** `run_suite.sh` pins the exact expected assertion count; the
runner must emit a matching `TESTS_COMPLETE` token. Bump the pin when adding
tests.

**Alternatives:** minimum-threshold check (defeats count-drift detection);
no check (a bypassed runner can fake green).

**Why:** two-file agreement catches accidental drift and bypassed/crashed
runners. Honest limit: it cannot stop deliberate forgery (the pin is
readable) — self-reporting has that ceiling.

## D8 — WorldStateSnapshot erases absent keys on restore

**Decision:** keys that did not exist before a test are ERASED on restore,
not set to null. Setting null poisons `get_state(key, default)` for typed
readers (returns null instead of the default). Self-tested in
`test_helpers.gd`.

**Why:** the poisoning variant broke two production actions
(`get_lumber`/`wait_out` `is_valid() -> bool`) during planner-test
development.

## D9 — Mirror test expectations follow production semantics

**Decision:** mirror corner expectations use the production formula's actual
outputs (e.g. (0,0) → (98,78) on a 100×80 grid, not the intuitive (99,79)) —
`map_to_local` returns cell centers, so the mirror axis is center-aligned.
The invariant tests assert involution/reversibility properties, not assumed
corner mappings.

**Why:** "tests verify intended map symmetry" — the symmetry property holds
for every cell; hard-coding an off-by-one corner expectation would pin a
guess instead of the formula.

## D10 — Golden replay comparison robustness

**Decision:** the golden comparison is field-specific and sort-stable:
- Only POSITIONS get a tolerance (0.5 per axis) — platform float drift in
  movement. Every other field (hp, level, kills, deaths, time) is compared
  EXACTLY: hp 100 → 99 or time 1 → 2 is a real gameplay change, not drift.
- Generated node names (`@StaticBody2D@83`) are normalized (counter → `#`)
  BEFORE sorting, and units sort by the normalized identity + type + team
  (position as tie-breaker) — never by raw node names, whose allocation
  counters could reorder output that normalization then erases.
- Checkpoints at frames 100/200/300 catch mid-run divergence even if it
  converges by the final frame; the final checkpoint's frame label is
  computed independently (the intermediate-frame array doesn't contain it —
  indexing it would raise out-of-bounds and mask the real diagnostic).

**Alternatives:** per-frame hashing (heavy, still sampled — frames are
continuous); broad numeric tolerance (accepts real state changes like
hp 100 → 99 — proven by sabotage: that exact change passed the original
±1.0 comparison and fails the field-specific one).

**Why:** platform/build float differences are noise; state changes are
signal. The tolerance must be able to tell them apart, field by field.

## D11 — Port scope: defer GOAP-coupled suites onto the post-restructure base

**Decision:** the CI-verified suite is ported onto upstream main after the
GOAP restructure (`Orders` removed, `ChooseTarget`/`ChooseTactics` split,
global `Navigation`, `wait_out` deleted, movement re-planned through
WalkLane goals), but the GOAP-coupled suites (planner, agent, goal, movement,
navigation, orders — 14 test classes) and the golden replay are DEFERRED, not
ported and not deleted. The ported subset is everything targeting seams the
restructure did not touch: skills/modifiers, spawns/camp_hire, collisions,
mirror tiles, helpers, and the whole-project parse/scene smokes, plus the
boot smoke (now on the real three-lane map) and the script-error budget.

**Why:** upstream main broke the GOAP action/goal contract repeatedly within
days of the port (2 breaking merges during the port window). Porting deep
GOAP behavior pins against a moving API produces tests that rot on arrival
and block merges; porting the harness + stable-seam coverage gives upstream
a CI floor immediately. The deferred suites live on the PR branch and the
fork's `test-*` branches; re-entry criteria are in `COVERAGE.md`.

**Consequences:** until re-introduction, upstream main has no automated
planner/agent/lifecycle coverage — regressions there will surface only as
boot-smoke-level symptoms (frozen simulation) or not at all. The golden
replay's committed checkpoints pin pre-restructure behavior and MUST NOT be
re-added without a fresh `--golden-update` recording; comparing new behavior
against old checkpoints would read every restructure change as a regression.

**Also fixed in this port** (regression-tested; still-live bugs found on the
new base): `camp_hire` pooled-gold semantics + gold-less-leader crash,
`passive_skills` null-safe leader lookups + `counter` flag preservation,
`modifiers` null-safe `get_value`/`get_velocity`, and the headless minimap
stall (`frame_post_draw` never fires without a display) that blocked the
map-ready chain before any unit spawned.

## D12 — Full port: GOAP suites re-pointed, golden replay re-recorded

**Decision:** contrary to the interim D11 deferral, ALL remaining GOAP-coupled
suites were ported onto the post-restructure base, and the golden replay was
re-recorded from scratch. Per-suite outcomes:

- Ported with contract updates: planner (class names Move/Navigate/Retreat/
  WaitForRegeneration; Recover chain Retreat -> WaitForRegeneration),
  agent signals/target/tactic, action lifecycles (now through the REAL
  Agent instead of a duplicated plan-follower — the duplication rule wins),
  goal interactions, GOAP integration, movement (native switches removed;
  blocking is soft repulsion), navigation (global Navigation autoload),
  order action (completion via player_order_complete/has_player_command),
  attack targeting (priority system deleted upstream; proximity + can_hit
  pinned).
- NOT ported, subject removed upstream: the orders-panel signal suite
  (panel + priority-init chain deleted). The surviving successor path
  (tactics_panel build_leaders) runs in every boot-smoke run.
- PINNED, not "fixed": ArriveAtDestination.is_valid() hard-false (activation
  commented out upstream; arrival is collision-driven). Re-activating it
  would change AI behavior mid-upstream-development — that call belongs to
  upstream. recover.gd's agent-vs-unit on_arrive inconsistency documented.

**Golden replay:** the old checkpoints pinned pre-restructure behavior and
were replaced with a fresh recording on the new base, verified
byte-identical across two recordings. Never diff new behavior against the
old snapshots.

**Production regressions the port caught (fixed, regression-tested):**
nine actions unplanned by the flipped action_contract.is_valid default,
get_lumber's null-return is_valid aborting plan searches, camp_hire gold
semantics, passive_skills counter-flag erasure + null lookups, modifiers
null-safety, and the headless minimap stall. Full list in COVERAGE.md.

## D13 — main's GOAP perf fix did not survive the merge; re-port it as its own change

**Decision:** the merged tree keeps **upstream's** pump — `Goap.physics_process`
iterates every unit with only an `if unit.agent` guard
(`goap/goap_system/goap.gd:34`). main's pre-merge perf commit `d15ca30` is NOT
re-applied: not the `ai_delay` stagger (`Unit.ai_delay = randi_range(0,6)`;
process a unit only when `ai_delay == 0`, then reset to 6, else decrement — a
~7-frame planning interval per unit with randomized phase), and not the
`all_units.erase(self)` on death that came with the `!unit.dead` guard. The gap
is recorded here, measured on the new base, and left open as a follow-up instead
of being resolved inside the merge.

**Alternatives:** graft both back during conflict resolution (rejected —
`goap.gd` and `Unit.gd` conflicted on both sides; a scheduling change smuggled
into a 36-conflict merge hides a behavior change in a merge commit, and both
mechanisms move frame-by-frame agent state, which is exactly what the golden
replay now pins at frames 100/200/300 — D5/D6/D12). Re-port after the merge as a
standalone, measured change with its own tests and a `--golden-update`
re-record (chosen). Do nothing (rejected — the cost is measurable, below).

**Why — measured on the merged tree:** `godot --headless --path prototype
res://game.tscn -- --perf` (`tests/perf_monitor.gd`, added by fbe1822). fps
holds at ~145 for the first ~35 s, then collapses deeper each cycle — 6 at
t=37 s, 5 at t=52 s, sustained 3–4 from t=68 s — while `all_units` grows
monotonically 151 → 175 → 197 → 213 → 228 and ticks/s falls from ~60 to ~30.
The *simulation* is stalling, not just rendering. Memory stays flat (127 →
135 MB) while node count climbs (2949 → 5114): growing per-tick work, not a
leak. `dup=0` because `recycle()` (`map/spawns.gd:129`) reuses cemetery units
without re-appending; the growth is new wave spawns on top of permanent corpses.

**What the gap costs on this base:** nothing in production code removes from
`all_units` (appends only: `map/spawns.gd:45`, `collision/collisions.gd:41`,
`map/map_manager.gd:107`); `Unit.die()` (`unit/Unit.gd:493`) hides the corpse
and hands it to the cemetery but leaves the entry in the list; and neither the
pump nor `Agent.goap_process` (`goap/goap_system/agent.gd:168`) checks `dead` —
so every corpse keeps full goal evaluation and planning every physics tick,
forever.

**Trap to avoid when re-porting:** `d15ca30`'s erase-on-death had no matching
re-append — only `create()` appended (`map/spawns.gd:45`), `recycle()` never
did. Erasing a corpse therefore removed it from the simulation permanently: its
respawn came back through `recycle()` invisible to the GOAP pump, to selection,
and to the UI. A re-port must either re-append on recycle or prefer the
pump-side guard (`if unit.agent and not unit.dead`), which skips corpse work
without mutating a list every other system owns.

**Also found while measuring:** the pump runs at 60 ticks/s, not the 30 Hz the
docs claim — `Engine.get_physics_ticks_per_second()` reports 60 even though
`project.godot` sets `common/physics_fps=30` (Godot 4 renamed that key to
`physics/common/physics_ticks_per_second`; the legacy name is ignored). So GOAP
planning costs 2× the documented rate, and the whole golden replay is recorded
at 60 Hz. Fixing the setting is the same class of decision as the stagger: it
changes frame-by-frame state and needs its own re-record, not a drive-by edit.

**Consequences:** the fps decay is live on main and invisible to the suite —
`run_suite.sh` gates on 300 ticks, not wall-clock, and `--perf` is deliberately
never part of gating. Re-entry criteria for the re-port: (1) measure before and
after with `--perf` and put the numbers in the commit message, (2) a regression
test that dead units are not planned for, (3) a golden re-record with the reason
stated in the commit (D6/D12), (4) keep it upstream-facing — `goap.gd` is
upstream-owned, so a fork-only divergence there conflicts again.

## D14 — Golden replay: ±1 hp tolerance under the staggered agent cadence

With the staggered agent pump (`goap_process` every 7th physics tick,
per-unit random start frame), the golden replay's exact-hp comparison became
racy: units regenerate +1 hp per second, and the regen tick straddles a
checkpoint boundary in ~50% of runs — observed as a stable 9910 vs 9911 flip
on the smoke pawn at checkpoint 1 (frame 100) across otherwise identical
runs (same seed, same `--fixed-fps 60`). The flip is timing quantization,
not a gameplay change: a real combat regression shifts hp by a hit (~45),
never by 1.

`smoke_runner._lines_match` therefore tolerates ±1 hp (positions keep their
existing drift tolerance; every other field stays exact). Re-recording does
NOT fix a 50/50 boundary race, and loosening further (e.g. ±5) would mask
real damage regressions — do not widen it. Note also that manual golden
checks must use the canonical flags (`--headless --fixed-fps 60`): the
checkpoints are frame-indexed and headless frames otherwise run uncapped.

## D15 — Arrival is a GOAP state transition, not a unit signal

**Decision:** after PR #239 review (rafaelcastrocouto), the arrival dispatch
introduced by the Track B signal fix was REPLACED. `Collisions` no longer
calls `unit1.on_arrive()` and nothing connects `unit_arrived`. Arrival is
detected in the single collision/movement loop and turned into state:
`ArriveAtDestination.advance_path(unit)` (renamed from `on_arrive`) advances
the path on a waypoint, or — on the FINAL arrival — latches
`has_path=false`, `has_destiny=false`, `arrived_at_destination=true` and
stops the unit. The five actions that had `on_arrive` hooks (`GetLumber`,
`Hide`, `ReturnLumber`, `Retreat`, `Order`) drive their effects from
`perform()` behind per-action latches (`cutting`, `is_hiding`,
`returning_wood`, `arrived_at_retreat`, `after_arive`), gated on the FINAL
arrival. Supporting changes: `Move.move`/`Navigate.follow_path` reset
`arrived_at_destination` on any newly issued movement, and `Move.stop` clears
`has_destiny` (previously never cleared), so the planner orders
`Navigate > Move` deterministically. Also added: a bounded per-agent
execution history (`Agent.record_event`) recording goal/plan/action
transitions plus movement/arrival/service sub-events, so tests and
`--freeze-report` can verify units perform the expected sequence.

**Alternatives:** keep the signal dispatch (rejected — per the review, using
`unit1.on_arrive` is a move backwards; movement checks must stay in one loop
with global GOAP calls, not distributed via per-agent Godot signals); keep
hooks but fire them only on final arrival via a global `Goap.arrive(unit)`
call (rejected — still a distributed callback; the state latch keeps one
source of truth and lets effects ride the plan system).

**Why:** the old hooks fired on EVERY route waypoint, so multi-waypoint
movements could deliver wood, hide, retreat-complete, or conquer before
reaching the actual destination; and hook dispatch duplicated the planner's
job of sequencing actions. The stagger cost is accepted: arrival effects now
run on the agent's next turn (up to ~116 ms after the collision), while
collision detection, path advancement, and targeting stay immediate.

**Consequences:** `Unit.on_arrive()`/`unit_arrived` remain declared/emitted
but unwired (like `unit_move_ended`) — do not rewire them. The old `agent.gd`
signal connection, `Agent.on_arrive`, and every action `on_arrive` hook are
gone; `tests/unit/test_arrival_dispatch.gd` pins the absence via a source
lint. Golden replay unchanged; boot smoke unchanged.

## D16 — Editor mode buttons: an off-signal is a group switch, not a deselect

**Decision:** `editor_ui.gd::_on_mode_toggled(active, mode_name)` emits
`mode_requested(mode_name)` when `active`, and on `active == false` emits `""`
**only when the button's `ButtonGroup` has no pressed button left**
(`group.get_pressed_button() == null`). One user action produces exactly one
mode signal, and button/tool-box visibility is decided once, in
`set_mode_active()`.

**Why:** Godot's press path unpresses the previously lit group member *before*
the newly pressed button reports its own `toggled(true)`
(`BaseButton::_unpress_group()`; `get_pressed_button()` is a live scan of the
group in 4.7.2 — `base_button.cpp:723-730`, a loop returning the first
`is_pressed()`, with no cached "current" member to go stale). The previous
one-liner, `mode_requested.emit(mode_name if active else "")`, read that
outgoing `toggled(false)` as "drop every mode": `_set_mode("")` ran
**re-entrantly inside the press**, its `set_mode_active(previous, false)`
cleared the button that was mid-press, so the incoming button's own signal
arrived as `toggled(false)` and the editor landed in `mode == ""` — the state
that hides every tool box. Owner report: "clicking Buildings shows no buildings
options". Lanes and Tiles looked fine only because their number-key shortcuts
bypass the `ButtonGroup`. Measured with a clean (non-re-entrant) probe on
4.7.2: `set_pressed(true)` on an unlit grouped button emits
`toggled(prev, false)` then `toggled(new, true)`, with the group already
pointing at the new button during the first emission.

**Consequences:** do not re-fix this by special-casing one mode button or by
deferring the emission — the guard is engine semantics. `allow_unpress = true`
keeps the real deselect (re-click the lit mode) working: the group is then
empty and `""` is still emitted, as are Escape and the number key. Host-driven
lit-state changes go through `set_pressed_no_signal()`, which emits nothing, so
GUI and host cannot ping-pong. Pinned by
`tests/unit/test_map_editor_tools.gd::_test_mode_button_press`, which drives
the buttons through a real `Button.set_pressed()` — the only route that can
reproduce the defect, since `push_input` cannot toggle a grouped button.

## D17 — Editor right-click picks a building by its selection footprint

**Decision:** `map_editor.gd::_buildings_pick()` measures the right-press
against the building's **selection footprint** — `collisions/select`'s position
and circle radius, held as `selection_position` / `selection_radius`, scaled
into viewport space by the canvas transform — with the distance to the ring
edge floored at 0. Selection data is filled by the game's own loader,
`Collisions.setup(building)`, on map install and on placement. `_drag_move`
applies the `grab_offset` recorded at the grab (press point → origin) so a
footprint grab does not jump the origin under the cursor, while the 64px snap
still runs on the origin.

**Why:** the pick compared the press to `node.position` only. A tower's
selection circle (r=45) is centred 20px above the origin and its art reaches
~68px above it, so a click on the visible body of a zoomed-in building measured
51-68 viewport px from the origin — outside the 48px reach — and the refusal
was silent, which read as "right-click can't select buildings". In-game
click-select already uses this footprint (`controls/selection.gd`:
`global_position + selection_position` through `Utils.circle_point_collision`),
so mirroring it keeps editor picking and gameplay picking the same shape
instead of inventing a third rule. `Collisions.setup()` is a pure data copy —
no quadtree insert, no `WorldState` write, no `map_manager` — so the editor may
run it on its own map copy without touching gameplay.

**Consequences:** stored positions are unchanged (`best["orig"]` is still
`node.position`), so dragging, snapping, saving, loading and the golden replay
are untouched; only what the pick *measures* changed. `_sync_one_building_selection`
skips nodes with no `selection_radius` (not Unit-derived) because
`Collisions.setup()` dereferences `select.shape.radius` unguarded — a
non-`CircleShape2D` select shape would error there. A near-miss press now logs
the distance ("Nearest building is 159 px away - right-click within 48 px to
grab it.") in the same viewport pixels the pick compared, instead of refusing
in silence. `Utils.click_distance()` is origin-based and deliberately **not**
mirrored: it is an attack-range helper, not a click-select helper. Pinned by
`_test_building_footprint_pick` (ring grab out of origin reach, drag delta,
grid snap, one undo action, near-miss log).

## D18 — Map-editor building color is derived from the saved `team`, not from saved sprite overrides

**Decision:** a building's editor color is produced by applying
`BuildingLogic.apply_editor_team_visuals` — the same `sprites/body` animation swap
(`"default"` / `"red"` / `"neutral"`) the placement paths already use — at two
points: when the scaffold builds a new map (`map_scaffold.gd::_add_building`), and
when any map is installed in the runtime editor
(`map_editor.gd::_install_map` -> `_sync_building_team_visuals`, walking
`buildings/<team>/<building>` and reading each building's own `team`). Sprite
overrides inside a building instance are **not** persisted, and ownership of an
instanced subtree is **not** widened to make them persist.

**Why:** "New map" set `team` on all ten scaffold buildings but recolored no
sprite, and every building scene ships the blue `"default"` animation, so a fresh
map — red castle included — came into the editor all blue. Persisting the recolor
is not available on these save paths: `PackedScene.pack()` writes overrides only
for nodes the packed root OWNS, and a building instance's sprites belong to the
instance. Measured on 4.7.2: `animation`, `visible` and `z_index` set on a
grandchild are all dropped across save+reload (the saved map holds zero
`animation =` lines and no instance-internal node blocks); only the instance
ROOT's `position`/`team`/`subtype` survive. The shipping maps do carry red/neutral
sprites in their files because they were authored in the Godot editor, which
tracks instance overrides — a runtime-built tree cannot reproduce that. Widening
ownership to flatten instance internals is the tempting wrong fix: it is what
produced the original "name clashes with buildings/blue/castle/hud" load errors
`map_scaffold.gd::_assign_owner` exists to avoid. `team` on the instance root is
therefore the durable color source, and the game already treats it that way
(`map_manager.setup_buildings` -> `Unit.reset_unit` -> `setup_team` -> `set_anim`),
so gameplay colors were never broken — only the editor previews were.

**Consequences:** a saved map reopened in the runtime editor is recolored on
install; a saved map opened in the **Godot editor's dock** still shows the shipped
blue art until the game boots (the owner chose to keep the recolor scoped to the
map editors on 2026-11-29 rather than recoloring in `map/maps/base_map.gd`
`_ready()` for every map load, which would put editor preview logic in the
gameplay load path). Pinned by `tests/unit/test_map_editor.gd::_test_scaffold_team_colors`
(all ten scaffold colors, each wanted animation really present in its
`SpriteFrames`, expectations checked against `one_lane_map.tscn`, plus
`team='red'` survives while the sprite override does not) and
`tests/unit/test_map_editor_tools.gd::_test_building_team_colors` (New map colors,
and an install whose sprites were pushed back to the shipped defaults recolors
from `team`).

## D19 — Ground tiles are one TileMapLayer per texture, and their order is the author's

> **Amended by D20.** The part of this entry that rejects "one TileSet per layer"
> argues that doing so "would stop grass↔mud↔brick transitions blending". Measured
> on 4.7.2, that is not true of the shipping ground TileSet: all 1484 of its
> `terrains_peering_bit` entries point at their own terrain, so no cross-texture
> blending was ever configured. D19's layer set, names and order stand; D20 adds the
> one-tile-set-per-layer palette gate on top of them.

**Decision:** a new map scaffolds **eight** ground layers — `Ground`, `Grass`,
`Grass Dark`, `Mud`, `Brick Old`, `Brick`, `Brick Square`, `Water` — all pointing
at the shipping maps' **one** ground TileSet, with `Water` translucent
(`modulate.a ≈ 0.5`) as the shipping maps draw it. The editors no longer carry a
hard-coded ground/walls/trees brush trio: they list whatever the map actually has
(`TileBrush.paintable_layers` — the `TileMapLayer` children of `tiles/ground` in
tree order, then the two contract layers), and the author reorders a ground layer
with Move layer up/down, which is `move_child` among `tiles/ground`'s children,
one undo step. `tiles/walls/Walls` and `tiles/trees/Trees` are never movable. The
validator still requires the three contract layers, but for the rest of
`tiles/ground` it checks **shape only** (right type, `tile_set` assigned) and
says nothing about how many layers there are or what order they sit in.

**Why:** the three shipping maps already have this layer set — the author paints
`Grass`/`Mud`/`Water` as separate layers, `Water` last so it reads as water over
the ground under it — while `map_scaffold.gd` produced only `Ground`, so a New map
did not match a shipped one and the per-texture structure had to be built by
hand. Godot draws a container's children in **tree order** and `PackedScene.pack()`
saves that order, so node order *is* the map's draw order and is already
persistent: reordering needs a `move_child` call and nothing else, and a saved
map reloads in the arrangement the author left it in (pinned through the
`map_store` roundtrip). Two alternatives were rejected. (1) *One TileSet per
layer*, each holding a single atlas source: the ground TileSet carries 7 terrains
and 1516 peering-bit entries, and terrain matching works only **within one
layer**, so splitting the atlases across TileSets would mean replicating those
terrain definitions per layer and would stop grass↔mud↔brick transitions blending,
buying a narrower tile dropdown for a real loss in how the map looks. Sharing one
TileSet keeps every layer able to paint any ground tile — the split is about
which layer a stroke lands on and what covers what, which is exactly what the
pick list already chooses. (2) *An exported `layer_order` array on `BaseMap`*: a
second source of truth for an order the tree already holds and already saves,
free to drift out of agreement with what actually draws.

**Consequences:** the tile tools' API changed shape — `TileBrush.BRUSHES` and
`layer_for_brush()` are gone (replaced by `GROUND_CONTAINER`, `CONTRACT_LAYERS`,
`paintable_layers`, `layer_for_path`, `layer_index`, `layer_move_target`,
`move_layer`), `walls_guard_message()` now takes the entry's **kind** rather than
a brush key, and both editors expose `selected_layer_path()` /
`selected_layer_kind()` instead of `selected_brush()`. `kind` is read off the pick
entry instead of derived from a name, so a ground layer called `Walls` cannot
confuse the guard. A hand-made map with a non-`TileMapLayer` node in
`tiles/ground` is now a validation error, because the editors would otherwise
offer it as a layer they then refuse to paint. Two engine notes this work
depended on, both probed on 4.7.2: the accessor is `Node.get_index()` —
`get_index_in_parent()` does not exist (`has_method` is false, pinned by
`tests/unit/test_tile_brush_logic.gd::_test_ground_order_watch`), and calling it
is not a silent `null`: the failed dynamic call prints a `SCRIPT ERROR` — which
this suite treats as a failure — and aborts the function, whose caller then
receives the default `0`, and a `0` handed to `move_child` means "move to the
top". (The `int(null) == 0` phrasing an earlier draft used is wrong twice over:
the abort happens before any conversion, and `int(null)` is itself a script
error.) So
the reorder maths targets the **neighbour layer's** index, which is also what
makes a move one slot in the order the author sees even when a stray node sits
between two layers; and `OptionButton.select()` does not emit `item_selected`, so
picker-side state (the Move buttons) is rebuilt by `refresh_tile_picker()` rather
than by a selection change, headless or otherwise. The undo recipe is exactly
reversible because the action records `move_child(layer, neighbour_index)` as do
and `move_child(layer, <index before the move>)` as undo — and the move is
performed BY that do method (both undo managers execute their do-methods at
`commit_action()`, which is how the dock's lane and building edits already work),
so nothing applies the move twice.
Pinned by `tests/unit/test_tile_brush_logic.gd` (`_test_layer_discovery`,
`_test_layer_reorder`, `_test_ground_order_watch`, `_test_move_refusal_note`),
`tests/unit/test_map_editor.gd` (`_test_scaffold_ground_layers`, the `tiles/ground`
shape checks in `_test_contract_gaps`), `tests/unit/test_map_store.gd` (a reorder
survives save/load) and `tests/unit/test_map_editor_tools.gd` (`_test_layer_reorder`:
gating, the refusal note logged per state change, selection kept by path, dropdown
follows the tree, one undo per move, a refused move changes nothing, an open stroke
committed first).

**Two things the review pass added, both because "it works when the editor did it"
is not the same as "it works when the author did it".**

*(a) The Godot dock's pick list follows the tree, whatever changed it.* The runtime
editor owns its undo stack, so its refresh hangs off `undo()`/`redo()`. The dock does
not: Ctrl+Z there is the editor's, and a hand drag of the layer in the Scene tree dock
is the author's. Refreshing only on mode-entry and on the dock's own Move left the
dropdown listing an order the map would not draw in — with live-looking Move buttons —
while painting stayed correct, which is the worst kind of stale UI because it is
half-truthful. `EditorPlugin` extends Resource, so there is no `_process` to poll from
(probed); the hook is `Node.child_order_changed`, which 4.7.2 exposes as a **signal**
(there is no `tree_order_changed`), emitted by `move_child` (and by `add_child` /
`remove_child`, but not by a no-op move) with the new order already visible inside the
handler. The dock watches the edited scene's `tiles/ground` container and rebinds the
watch per scene; the plugin funnels `_edit`, `scene_changed` and `scene_closed` into
one `_sync_dock_to_scene` that refreshes once per scene ROOT — `_edit` because it is
the reliable "the edited object changed" hook (`scene_changed` is documented for a
scene that has just been opened, not for switching between two already-open tabs), and
`scene_closed` DEFERRED, because that signal fires while the closing scene is still in
the tree and reading it immediately would rebind the watch to a container about to be
freed. Polling was the other option and was rejected: it re-reads the tree every frame
to catch something the engine already announces.

*(b) A greyed Move button is explained, not just greyed.* The acceptance wording
wanted "button greyed AND the host saying so in the log", and a disabled Godot Button
never emits `pressed` from a click — so a real click on a greyed button logged nothing,
and only a test that emits the signal could reach the host's refusal. Rather than
choose between greying (good default) and a live-but-refusing button (log-only),
`TileBrush.move_refusal_note()` computes the reason from the **same pick-list snapshot**
the greying uses — so the note and the buttons cannot disagree — and both editors log it
when the selection lands, once per state change rather than once per click. The hosts'
`pressed`-path refusals still log `REFUSED:` for a request that arrives anyway. What
the note is derived from is a pick entry, so `kind` (from the tree) decides and a ground
layer someone named `Walls` is still movable.

Manual residue: the dock's reorder and the editor's feel under a live cursor
(`plans/M7.md`).

## D20 — A layer paints one tile set: the one it is named after

**Decision:** a ground layer paints with exactly ONE tile set — the one its name
answers to — in both editors. "Tile set" here means one `TileSetAtlasSource` (one
texture and its tiles): the eight ground layers keep sharing the shipping maps'
single ground `TileSet` resource, and the rule is a gate on the pickers plus a
guard on the paint path, not a restructure of the maps. `list_layer_tiles(map_root,
layer, kind)` returns that one source's tiles for a ground layer and the whole
TileSet for the two contract layers; `tile_refusal_note()` refuses a foreign source
before a stroke opens; `palette_refusal_note()` explains a picker that is empty
because nothing in the TileSet is named after the layer. The mapping is DERIVED
from the layer name (`named_tile_source_id`: the source's `resource_name`, then the
same words in the other order, then the atlas texture's file name), so there is
nowhere else for it to be kept in sync. Cells painted before the rule are left
alone — `three_lane_map`'s 180 `Brick`-source tiles sitting on its `Brick Square`
layer (15 in `one_lane_map`, none in `campaign_map`) keep drawing, the validator
says nothing about them, and no new stroke can put one there.

**Alternatives:** (1) *Split the ground TileSet into one TileSet resource per
texture* — the literal "one tile set per layer", and the option D19 rejected.
Rejected again: the ground TileSet is `resource_local_to_scene`, so each shipping
map carries its own embedded copy, and the split would rewrite all three maps, the
validator's `tile_set` shape check, and the save roundtrip, to store a mapping the
layer name already states. (2) *Filter by TERRAIN instead of by source* — the
TileSet's seven terrain names are exactly seven of the eight layer names, so it
looks ready-made. Rejected: the `Ground` layer's four tiles carry **no** terrain at
all, so a terrain filter would leave the map's base layer unpaintable, and it would
read an autotiling concept as an authoring rule. (3) *Let the author pick which set
a layer uses, one at a time.* Rejected for now: the layer name already is that
switch — rename the layer and the palette follows the name — while a stored
per-layer binding is a second source of truth that disagrees with the tree the
moment the author edits the node in the Scene tree.

**Why:** the maps were already this way, and the one reason D19 gave for refusing
the restriction does not hold in this asset. Probed on 4.7.2 against the shipping
ground TileSet: its eight sources hold 1484 `terrains_peering_bit` entries, and the
terrain ids those bits point at are 0, 1, 2, 3, 4, 5, 6 with counts 188 / 188 / 188
/ 252 / 228 / 220 / 220 — each id appears only inside its OWN source's bits, so
there is not one cross-terrain peering bit anywhere in the ground TileSet, and no
grass-into-mud blending was ever configured to lose. (D19's 1516 counts the whole
scene including the walls TileSet's 32.) And the maps already paint this way almost
everywhere: in all three shipping maps `Ground`→0, `Grass`→1, `Grass Dark`→2
(`Dark Grass`), `Brick Old`→4, `Brick`→3, `Mud`→6 and `Water`→7 each use a single
source, with ONE exception — `Brick Square` also carries 180 `Brick`-source cells in
`three_lane_map` (15 in `one_lane_map`, none in `campaign_map`) beside its own 7099 /
2931. D19's warning that splitting the atlases "would stop grass↔mud↔brick transitions
blending" described a capability the asset does not have. So this is a gate on
existing practice: a layer's picker shows its own texture's tiles — 4 for `Ground`, 47
for `Grass`, 51 for `Mud` — instead of the shared TileSet's 355, "which layer do I
paint mud on" stops being a free choice the author can get wrong, and autotiling loses
nothing.

**Consequences:** `list_layer_tiles` gained `map_root` and `kind` (both editors and
`test_map_store.gd` pass them), and `named_tile_source_id` / `names_match` /
`keeps_whole_tile_set` / `layer_palette` / `source_label` / `tile_set_names` /
`tile_refusal_note` / `palette_refusal_note` are new. The mapping runs in three tiers
and the order is pinned BOTH ways: `Ground` and `Grass` are the SAME texture
(grass.png), so a source's own name must win before its texture or the base layer would
be handed the autotiling grass set; and an EXACT name wins over the same words reordered
even when the reordered source is listed first, so a hand-built TileSet carrying both
`Grass Dark` and `Dark Grass` cannot make the answer depend on listing order.
`keeps_whole_tile_set` reads **the tree** first — the identity of the two contract
nodes, then whether the layer's parent is `tiles/ground` — and only falls back to the
pick list's `kind` when the tree cannot answer (no `map_root`, or a layer that is
neither of the two contract nodes nor a `tiles/ground` child), which is the same
monotone-safety the M7 review pass demanded of the walls guard: a ground layer someone
NAMED `Walls` stays restricted, and a stale `walls` kind cannot open a ground layer's
palette. The two contract layers are exempt because Walls' two sources ARE the teams
(0 = blue, else red) — narrowing it would make the enemy's walls unpaintable — and Walls
and Trees already use exactly one TileSet each, the one they are named after. A paint
that arrives with a foreign source is refused BEFORE the stroke or the `UndoRedo` action
opens, so a refused stroke is never half an undo step — and the note names only what it
can honestly identify: the layer's own set comes from the layer's own TileSet, so it
gets a name, while the refused tile is reported by source ID, because source ids collide
between TileSets (ground 0-7, walls 0-1, trees 0) and labelling it from the target
layer's TileSet would blame a set the tile never came from. A layer whose picker is
empty cannot be painted "with nothing" either: `set_cell(coords, -1, …)` is an ERASE
(pinned in `test_tile_brush_logic.gd`), and an empty `OptionButton` still reports item 0
selected, so both editors bail out loud before the stroke instead of deleting ground
under a "Paint tiles" label — the Godot dock lacked that bail until the review pass
caught it, and it now closes a stroke when the layer dropdown changes mid-drag, as the
runtime editor has since M7. Both editors say which set the layer answers to on entering
tile mode; a layer named after nothing (`Sand`) reads "no tiles", says why once per
state, names the sets it could be renamed to, and refuses a paint out loud, while a
layer with no TileSet at all is told THAT instead — renaming it could not help. Those
notes are deduplicated per state, and the memory is dropped when the editor moves to
another map or another edited scene, so the next map's identically named layer is
explained rather than silently swallowed. The mapping is also what the save roundtrip is
tested against, and one caveat is worth stating: `map/tool/mirror_tiles.gd` is a @tool
mirror script attached to NO shipping map, and it copies a cell's own source to its
twin without consulting this rule — if anyone ever attaches it, it would propagate
pre-rule foreign cells the same way it propagates legal ones.
Pinned by `tests/unit/test_tile_brush_logic.gd` (rewritten
`_test_list_layer_tiles`, new `_test_named_tile_source` read off the real shipping
TileSet, new `_test_palette_guards`), `tests/unit/test_map_editor_tools.gd`
(`_test_layer_tile_sets`: the whole rule driven through the runtime editor,
including a foreign tile reaching the paint path via the documented
`OptionButton.select()`-does-not-emit quirk) and `tests/unit/test_map_store.gd`
(the palettes survive the save roundtrip — eight reloaded layers answering to eight
different tile sets — because the mapping reads the SAVED TileSet's `resource_name` and
texture path). `test_tile_brush_logic.gd` also pins the Godot fact the empty-picker bail
rests on: `set_cell(coords, -1, …)` erases. Pin 991 -> 1152. No shipping map files
changed, no golden re-record (the editor is not in the golden path).

Manual residue: what the narrower pickers feel like under a live cursor in both editors
— whether one texture's worth of tiles (4 for `Ground`, 47 for `Grass`, 51 for `Mud`) is
easier to read than the shared TileSet's 355 — and whether the dock's canvas clicks feel
right now that an empty picker refuses out loud (`plans/M8.md`).

## D21 — The tile picker is a preview grid three textures wide

**Decision:** the tile picker in BOTH editors is one shared control,
`addons/map_editor/tile_picker.gd`: a `Button` whose face keeps reading the picked
tile's label exactly as the `OptionButton`'s did, opening its own `PopupPanel` →
`ScrollContainer` → `GridContainer` **three cells wide**, one 64px preview per cell,
its `(source, atlas)` label in the cell's tooltip. The popup is capped at 320px tall
and scrolls its own overflow, which makes it the ONE transient scrollable region in
either editor: the M6 rule that nothing in the panels scrolls out of reach stands
unchanged, because a popup is a window the author opens on purpose and closes on a
pick, not a control sitting in the tool panel. The preview box drops 96px → 64px,
and the picker keeps the dropdown's API — `clear` / `add_item` / `item_count` /
`get_item_text` / `select` / `selected` / `disabled` / `item_selected` — so neither
host's selection code changed and `select()` keeps the engine's "a state change is
not a click" behaviour.

**Alternatives:** (1) *Keep the `OptionButton` and shrink the icons.* Rejected: an
`OptionButton` popup is a `PopupMenu`, and a `PopupMenu` is one item per row with no
column layout of any kind in 4.7.2 — smaller previews would not make the list wider,
it would only make 47 rows of them shorter, and the 96px box existed because an 8px
atlas cell is unreadable at native size. (2) *An inline 3-wide grid inside TileTools.*
Rejected: 16 rows of previews means a ScrollContainer **in the panel**, which is
exactly what M6 ruled out, and TileTools would then be taller than the window. (3)
*Paginate the tile list behind a "more" button.* Rejected: it hides the shape of the
atlas, which is the thing an author is looking at when choosing an autotiling tile,
and it adds state to a picker that has none.

**Why:** measured against the shipping ground TileSet, a ground layer's picker is one
texture's tiles (D20) — 4 for `Ground`, 47 for `Grass` and `Dark Grass`, 55 for `Brick`
— so at 96px per row one dropdown was a 47-to-55-row stack ~4700px tall against a
window whose viewport is 800x600: only the first handful was ever reachable, and the
rest was unreachable rather than merely out of view. Three across is 3×64 + 2×6 = 204px
wide and 16 rows = 1114px tall, which capped to 320px fits on screen with the rest of
the atlas inside the popup where it can be scrolled. Measured on 4.7.2 through the real
editor scene with `Grass` selected: the grid is `204 x 1114`, the scroller it sits in is
`212 x 320` (the cap), the popup `220 x 328`, and once the layout has sorted the
`ScrollContainer`'s vertical bar reports `visible = true`, `max_value = 1114`,
`page = 320` — the atlas really is scrollable rather than clipped. Engine facts probed on 4.7.2 while
building it: 4.7.2's `PopupPanel` has no `post_popup()`/`popup_post()` (`Window.popup(rect)`
is the non-exclusive open), a `ScrollContainer` asks for no height of its own — its
minimum size is (content, 0), which is what lets the cap decide the popup's height —
and `GridContainer` spacing comes from the theme constants `h_separation`/`v_separation`,
so a `separation` override is stored and never consulted. The two editors' pickers are
now the same file rather than the same wording maintained twice.

**Consequences:** `editor_ui.gd`'s `TILE_ICON_PX` is gone (the picker's `PICKER_ICON_PX`
is the one number); `tile_brush_logic.tile_icon()`'s 96 default stays — pinned by
`test_tile_brush_logic.gd` — but its comment no longer claims the dock uses it, because
callers now pass the size they lay out with. The grid cells are toggle `Button`s lit
with `set_pressed_no_signal`, so moving the selection can never look like a click on
another tile, and clicking the cell that is already lit re-lights it: the picker is
never left holding nothing, which matters because a picker holding nothing is the state
the D20 bail exists to catch. `BaseButton` has no `press()` to call headless, so the
cell click is driven through its own `toggled` path in the tests. The parity claim is
pinned both halves: the runtime side by the control's own `resource_path`, and the dock
half — editor-only, never instantiated headless — by reading `editor_dock.gd`'s source
for the same preload. The scroll-containment helper in `test_map_editor_tools.gd` no
longer descends into `Window` children, which is the difference this change draws: the
panels never scroll, a popup scrolls its own overflow. Pin 1152 -> 1178. No shipping map
files changed, no golden re-record (the editor is not in the golden path).

Manual residue: what three-wide actually feels like under a live cursor in both editors —
whether the scrollbar that the layout does take (measured headless: visible, `max_value`
1114, `page` 320) is comfortable to drag on a 16-row atlas, whether 64px previews are
big enough to tell a `Grass` corner tile from a `Grass Dark` one, whether the popup lands
where the author expects it under the picker's face, and whether the same popup behaves
inside the Godot editor's dock panel as it does in the running game (`plans/M8.md`, and
the D20 residue about what the narrower pickers feel like).
