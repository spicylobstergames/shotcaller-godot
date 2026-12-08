#!/usr/bin/env bash
# Runs the full verification suite for shotcaller-godot.
#
#   ./tests/run_suite.sh [godot-binary]
#
# Checks:
#   1. Unit/integration test suite (headless)
#   2. Boot smoke test: boots the REAL game and simulates gameplay
#   3. Golden replay: deterministic end-state checkpoints of the real game
#   4. Script-error budget: ANY "SCRIPT ERROR" in any run fails the suite
#
# The golden checkpoints were RE-RECORDED on the post-restructure base
# (DECISIONS.md D11/D12): the pre-restructure snapshots pinned deleted
# behavior and could not be ported.
#
# Exit codes: 0 = all green, 1 = failures (see output).
set -u

# Per-step timeout in seconds — a runner that never quits must fail, not hang.
STEP_TIMEOUT="${STEP_TIMEOUT:-180}"

# Expected number of unit-suite assertions. This pins the count in a DIFFERENT
# file than the reporter: a runner that crashes, hangs, or is bypassed cannot
# fake a green result without editing both files. Bump this when you add
# tests — the suite will fail with the actual count until you do.
# Bumped 781 -> 810 for the two windowed-mode defect regressions in
# test_map_editor_tools.gd: the mode buttons driven through a real Button press
# (clicking a mode left the left tool panel with no tool box), and Buildings
# mode picking a building by its selection footprint instead of its origin
# (right-clicking a building's body did nothing, in silence).
# Bumped 810 -> 827 for team COLORS: test_map_editor.gd now checks the scaffold's
# buildings animate their team color (and pins that sprite overrides inside a
# building instance do NOT survive pack()), and test_map_editor_tools.gd checks
# a New map's colors plus the install-time re-derivation from each building's
# saved `team`.
# Bumped 827 -> 957 for the ground-layer rework: a new map now scaffolds ONE
# TileMapLayer per ground texture (Ground, Grass, Grass Dark, Mud, Brick Old,
# Brick, Brick Square, Water — the shipping maps' own tiles/ground) and both
# editors pick which one a click paints, in the map's own draw order, with Move
# layer up/down reordering a ground layer. test_tile_brush_logic.gd covers layer
# DISCOVERY (paintable_layers / layer_for_path / layer_index) and the reorder
# maths (layer_move_target / move_layer: both ends, the walls/trees refusals, the
# undo-index recipe, a stray non-TileMapLayer in tiles/ground); test_map_editor.gd
# checks the scaffold's layer set against one_lane_map.tscn and the validator's
# new tiles/ground shape rules; test_map_store.gd pins that a reorder survives
# the save/load roundtrip; test_map_editor_tools.gd drives the runtime editor's
# layer dropdown and Move buttons (gating, one undo action per move, the dropdown
# following the tree, a refused move, a stroke committed before a move).
# 957 -> 991 on top of that, for what the review pass turned up:
#   +10  the engine hook the GODOT dock follows the tree with. The dock is
#        editor-only and never instantiated headless, so the hook it relies on is
#        what gets pinned: Node.child_order_changed is a SIGNAL (no
#        tree_order_changed exists), it fires on move_child in both directions and
#        on remove_child, the new child order is already visible inside the
#        handler, and Node.get_index_in_parent() really is absent.
#   +12  move_refusal_note: why a greyed Move button is greyed, said out loud
#        (ends of the ground run, the two contract layers, an unknown path, a map
#        with one ground layer) — kind decides, never the layer's name.
#   +7   the same notes driven through the real runtime editor's dropdown, and
#        that a note is reported once per state, not once per click.
#   +3   the walls guard is about the walls LAYER: a stale or unresolved pick kind
#        cannot let a stroke into it, while the ground layers stay unguarded.
# 991 -> 1152 for the single-tile-set-per-layer rule (DECISIONS.md D20):
#   +104 test_tile_brush_logic.gd: the name -> atlas-source mapping read off the REAL
#        shipping TileSet (all eight layer names, the reversed 'Dark Grass', the four
#        sources nobody named, case, '_', and the two sources that share grass.png so
#        a NAME has to beat a TEXTURE for the base layer); tier 3 measured on its own
#        with a REAL res:// texture, because every fixture in this file uses
#        PlaceholderTexture2D and has no path to match on; tier order pinned the other
#        way too (an exact name beats the same words reordered, even when the
#        reordered source is listed FIRST); list_layer_tiles now returns ONE tile set
#        for a ground layer and the whole TileSet for the two contract layers (Walls'
#        sources ARE the teams, and the trees layer outranks a stale pick kind); the
#        paint guard (own set allowed, a foreign set refused in words that reports the
#        foreign tile by ID rather than naming a tile set it cannot identify, erase
#        never refused, a stale 'walls' kind cannot open a ground layer's palette
#        because the TREE decides, a tiles/ground layer merely NAMED 'Walls' stays
#        restricted, and no map_root does not mute the guard); the empty-palette note
#        plus the DIFFERENT note for a layer with no TileSet at all (renaming it cannot
#        help); and a pinned Godot 4.7 fact — set_cell(coords, -1, …) is an ERASE,
#        which is why a paint path must bail on an empty pick list.
#   +55  test_map_editor_tools.gd: the same rule driven through the real runtime
#        editor — Tiles mode says which set the layer paints, each ground layer's
#        dropdown holds exactly one set and eight layers get eight different ones,
#        Walls keeps both team sources, a stroke with the layer's own set paints, a
#        foreign tile reaching the paint path (a pick list never rebuilt, the
#        documented OptionButton.select() quirk) paints NOTHING and opens no undo
#        action while the refusal lands in the log WITHOUT naming a tile set it cannot
#        identify, and a layer named after nothing reads "no tiles", explains itself
#        once per state, and says out loud that it refuses to be painted into.
#   +2   test_map_store.gd: every ground layer still lists EXACTLY ONE tile set after
#        the save/load roundtrip and the eight reloaded layers answer to eight
#        DIFFERENT ones (the mapping reads the SAVED TileSet's resource_name and its
#        texture's res:// path — a whole shared TileSet coming back would mean the
#        mapping was lost in the save).
# 1152 -> 1178 for the tile picker becoming a preview GRID three textures wide
# (DECISIONS.md D21):
#   +25  test_map_editor_tools.gd: the picker is no longer an OptionButton (whose
#        PopupMenu is one-item-per-row with no column layout at all in 4.7.2) but a
#        PopupPanel holding a GridContainer THREE cells wide; the grid is exactly
#        3 previews across and 47 tiles stand 16 rows tall instead of 47; the popup
#        is capped to POPUP_MAX_HEIGHT and the grid is taller than the box it is
#        shown in, so a whole atlas scrolls INSIDE the popup rather than off the
#        bottom of the screen; a cell click reaches the host as ui.selected_tile()
#        through the engine's own toggle path (BaseButton has no press() to call
#        headless), the popup closes on the pick, clicking the already-lit cell
#        re-lights it instead of leaving the picker holding nothing, select() still
#        emits nothing (the same quirk both hosts rebuild their pick lists on), and
#        both editors are pinned to the ONE shared control rather than two copies.
#   +1   the empty picker says "no tiles" on its own face, not only inside its popup.
#   +146 tools/map_forge: forged maps pass the editor validator with no errors, every
#        lane floods end to end with its gates open, blue and red inventories are
#        rotation twins with the lane names swapped, painted coverage is closed under
#        the tile mirror (walls under the span mirror), the learned tile grammar covers
#        every layer the forge paints, the layout specs author only the blue half,
#        forging the same spec twice gives the identical cell signature, and the new
#        game menu offers each of the four maps as a scene that exists.
EXPECTED_UNIT_TESTS="${EXPECTED_UNIT_TESTS:-1324}"

# Godot binary: argument > GODOT env var > "godot" on PATH.
GODOT="${1:-${GODOT:-godot}}"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SMOKE_TICKS="${SMOKE_TICKS:-300}"

# Keep Godot's user-data writes inside the repo (sandbox/CI friendly).
export HOME="${GODOT_HOME:-$PROJECT_DIR/../.godot-home}"
mkdir -p "$HOME"
# user:// (e.g. tests writing temp scenes) resolves under XDG_DATA_HOME, not
# HOME, so redirect it the same way for sandboxed/CI checkouts where the real
# $HOME is not writable. An existing XDG_DATA_HOME wins so a dev's user://
# data never silently splits across trees.
export XDG_DATA_HOME="${GODOT_DATA_HOME:-${XDG_DATA_HOME:-$PROJECT_DIR/../.godot-home}}"
mkdir -p "$XDG_DATA_HOME"

# Logs default INSIDE the checkout: CI's upload-artifact step takes
# .test-logs/ relative to the checkout, so the old ../.test-logs default
# (outside it) never produced an artifact — the PR #242 failure could not be
# diagnosed from CI at all. Override with TEST_LOG_DIR to keep logs elsewhere.
LOG_DIR="${TEST_LOG_DIR:-$PROJECT_DIR/.test-logs}"
mkdir -p "$LOG_DIR"

failures=0

echo "=== [0/3] Build Godot resource/class cache (needed on fresh checkouts) ==="
timeout "$STEP_TIMEOUT" "$GODOT" --headless --import --path "$PROJECT_DIR" > "$LOG_DIR/import.log" 2>&1
import_rc=$?
if [ "$import_rc" -ne 0 ]; then
	echo "FAIL: --import exited $import_rc — see $LOG_DIR/import.log"
	failures=$((failures + 1))
fi
if [ ! -f "$PROJECT_DIR/.godot/global_script_class_cache.cfg" ]; then
	echo "FAIL: --import did not produce the global script class cache — see $LOG_DIR/import.log"
	failures=$((failures + 1))
fi
# The import step runs the real editor, so it compiles every @tool plugin
# script. A plugin parse error (e.g. a const shadowing a native class) would
# otherwise ship a broken editor feature while suite/smoke/golden stay green.
import_errors=$(grep -c "SCRIPT ERROR" "$LOG_DIR/import.log" || true)
if [ "$import_errors" -gt 0 ]; then
	echo "FAIL: --import produced $import_errors SCRIPT ERROR(s) — see $LOG_DIR/import.log"
	grep "SCRIPT ERROR" "$LOG_DIR/import.log" | sort -u | head -10
	failures=$((failures + 1))
fi

echo "=== [1/3] Unit + integration suite ==="
timeout "$STEP_TIMEOUT" "$GODOT" --headless --path "$PROJECT_DIR" res://tests/test_runner.tscn \
	> "$LOG_DIR/suite.log" 2>&1
suite_rc=$?
grep -E "TESTS_COMPLETE|All .* tests passed|tests failed" "$LOG_DIR/suite.log" | tail -2
errors=$(grep -c "SCRIPT ERROR" "$LOG_DIR/suite.log" || true)

# The result is never taken on faith: the runner must emit the completion
# token, report zero failures, and report a plausible number of executed tests.
token_line=$(grep -E "^TESTS_COMPLETE: passed=[0-9]+ failed=[0-9]+$" "$LOG_DIR/suite.log" | tail -1)
if [ -z "$token_line" ]; then
	echo "FAIL: unit suite never emitted TESTS_COMPLETE token (runner crashed, hung, or was bypassed)"
	failures=$((failures + 1))
else
	passed=$(echo "$token_line" | sed -E 's/TESTS_COMPLETE: passed=([0-9]+) failed=[0-9]+/\1/')
	failed=$(echo "$token_line" | sed -E 's/TESTS_COMPLETE: passed=[0-9]+ failed=([0-9]+)/\1/')
	if [ "$failed" -ne 0 ]; then
		echo "FAIL: unit suite reports $failed failed test(s)"
		failures=$((failures + 1))
	fi
	if [ "$passed" -ne "$EXPECTED_UNIT_TESTS" ]; then
		echo "FAIL: unit suite ran $passed test(s), expected $EXPECTED_UNIT_TESTS (update EXPECTED_UNIT_TESTS in run_suite.sh when adding tests)"
		failures=$((failures + 1))
	fi
fi
if [ "$suite_rc" -ne 0 ]; then
	echo "FAIL: unit suite exited $suite_rc"
	failures=$((failures + 1))
fi
if [ "$errors" -gt 0 ]; then
	echo "FAIL: unit suite produced $errors SCRIPT ERROR(s) — see $LOG_DIR/suite.log"
	grep "SCRIPT ERROR" "$LOG_DIR/suite.log" | sort -u | head -10
	failures=$((failures + 1))
fi

echo "=== [2/3] Boot smoke test ($SMOKE_TICKS ticks of the real game) ==="
timeout "$STEP_TIMEOUT" "$GODOT" --headless --path "$PROJECT_DIR" res://game.tscn -- \
	--smoke --smoke-ticks="$SMOKE_TICKS" \
	> "$LOG_DIR/smoke.log" 2>&1
smoke_rc=$?
grep -E "SMOKE_RESULT" "$LOG_DIR/smoke.log" | tail -1
errors=$(grep -c "SCRIPT ERROR" "$LOG_DIR/smoke.log" || true)
if [ "$smoke_rc" -ne 0 ] || ! grep -q "SMOKE_OK" "$LOG_DIR/smoke.log"; then
	echo "FAIL: boot smoke exited $smoke_rc — see $LOG_DIR/smoke.log"
	grep -E "SMOKE_FAIL|SCRIPT ERROR" "$LOG_DIR/smoke.log" | sort -u | head -10
	failures=$((failures + 1))
fi
if [ "$errors" -gt 0 ]; then
	echo "FAIL: boot smoke produced $errors SCRIPT ERROR(s)"
	grep "SCRIPT ERROR" "$LOG_DIR/smoke.log" | sort -u | head -10
	failures=$((failures + 1))
fi

echo "=== [3/3] Golden replay (deterministic state hash, 300 frames) ==="
timeout "$STEP_TIMEOUT" "$GODOT" --headless --fixed-fps 60 --path "$PROJECT_DIR" res://game.tscn -- \
	--smoke --golden --smoke-ticks="$SMOKE_TICKS" \
	> "$LOG_DIR/golden.log" 2>&1
golden_rc=$?
grep -E "GOLDEN" "$LOG_DIR/golden.log" | tail -1
errors=$(grep -c "SCRIPT ERROR" "$LOG_DIR/golden.log" || true)
if [ "$golden_rc" -ne 0 ] || ! grep -q "GOLDEN_OK" "$LOG_DIR/golden.log"; then
	echo "FAIL: golden replay exited $golden_rc — behavior diverged from the recorded snapshot"
	grep -E "GOLDEN_FAIL|SCRIPT ERROR" "$LOG_DIR/golden.log" | sort -u | head -10
	failures=$((failures + 1))
fi
if [ "$errors" -gt 0 ]; then
	echo "FAIL: golden replay produced $errors SCRIPT ERROR(s)"
	failures=$((failures + 1))
fi

if [ "$failures" -eq 0 ]; then
	echo "=== SUITE GREEN: unit tests, boot smoke, golden replay, zero script errors ==="
	exit 0
else
	echo "=== SUITE RED: $failures check group(s) failed ==="
	exit 1
fi
