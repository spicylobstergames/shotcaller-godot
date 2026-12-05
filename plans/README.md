# plans/ — machine-readable work items

One file per open work item, intended to be handed to an implementing agent
one at a time. The prose rationale lives in `../IMPROVEMENT_PLAN.md`; these
files carry the machine-checkable fields.

## Schema (YAML front matter + markdown body)

```yaml
---
id: E1                     # stable id, matches the file name
title: ...                 # short imperative title
track: A|B|C|D|E|F|M       # IMPROVEMENT_PLAN track
status: open|blocked-on-decision|done
decision_required: false   # true => do not start without the owner's call
depends_on: [C1]           # ids that must land first
files: [...]               # expected touch set
verify: [...]              # commands that must pass
acceptance: [...]          # observable, testable outcomes
---
```

## Ground rules for the implementing agent

- One item per branch/commit; keep the diff to `files`.
- Run `verify` before claiming done; the full suite is the definition of done:
  `TEST_LOG_DIR="$PWD/.test-logs" ./tests/run_suite.sh <godot>`.
  Fast inner loop: `TEST_LOG_DIR="$PWD/.test-logs" ./tests/run_goap_lint.sh <godot>`.
- Comments/tests/docs only unless the item says otherwise; no drive-by refactors.
- Adding tests means bumping `EXPECTED_UNIT_TESTS` in `tests/run_suite.sh`
  and registering the file in `tests/run_tests.gd`.
- A behavior change that moves frame-by-frame state needs a golden re-record
  with the reason in the commit (`tests/record_golden.sh`, DECISIONS D6/D12).

## Status snapshot

| Item | Track | Status |
|------|-------|--------|
| C1, C2 | C | dropped 2026-11-21 (owner decision: no planner change; see IMPROVEMENT_PLAN.md Track C / DECISIONS D15) |
| D1–D3 | D | open |
| D4 | D | done 2026-11-14 |
| E1 | E | done 2026-11-14 |
| E2, E3 | E | open |
| E4 | E | done 2026-11-14 |
| F1 | F | done 2026-11-14 |
| F2 | F | open |
| M1 | M | done 2026-11-21 (coordinate fix 52792ac; user-verified in editor) |
| M2 | M | done 2026-11-21 (user-verified in editor) |
| M3 | M | implemented 2026-11-21 (TileMapLayer port done; awaiting user editor verification) |
| M4 | M | done 2026-11-23 (runtime map editor verified windowed by the user; suit green; two follow-up gaps found) |
| M5 | M | implemented 2026-11-23 (Mirror paint toggle + Move things drag mode; regression-tested headlessly; awaiting user windowed verification) |
| M6 | M | implemented 2026-11-26 (mode panel 1-4 + right-click move; regression-tested headlessly); three owner windowed defects fixed 2026-11-29 on `fix/m6-buildings-mode-click` (mode-button group switch D16, footprint picking D17, new-map team colors D18; pin 781 -> 827); awaiting user windowed re-verification |
| M7 | M | implemented 2026-12-01 on `feature/editor-ground-layers` (scaffold now makes one ground layer per texture like the shipping maps; both editors pick the layer from the map's own list and reorder a ground layer with Move up/down, one undo step, order saved; D19; pin 827 -> 991 — a review pass then fixed six real defects, the largest being the Godot dock's pick list going stale on an editor-side Ctrl+Z or a hand Scene-tree reorder, now following `tiles/ground`'s `child_order_changed` signal); awaiting user windowed verification (`plans/M7.md` checklist, 9 items) |
| M8 | M | implemented 2026-12-02 on `feature/editor-layer-tile-sets` (a ground layer now paints ONE tile set — the atlas source its name answers to — in both editors, while Walls/Trees keep their whole TileSet; the paint path refuses a foreign set before the stroke opens, refuses an empty pick list out loud rather than erasing, and both editors say which set a layer answers to; the mapping is derived from the name, so nothing is stored to drift; D20 plus an amendment on D19, whose stated reason for refusing this was measured to be wrong; pin 991 -> 1152 — an adversarial review pass then fixed six real defects, the largest being the Godot dock's paint path falling through to `set_cell(coords, -1, …)` (an ERASE) when a layer's picker had no tiles, plus a refusal note that named the wrong tile set, a tier order the code did not implement, a `null == null` tree test, a mid-drag stroke the dock never closed, and notes deduplicated across maps/scenes); awaiting user windowed verification (`plans/M8.md` checklist, 11 items); the checklist's item 9 follow-up then landed on the same branch — the tile picker is now one shared control in both editors, a preview grid three textures wide with the atlas scrolling inside its popup (D21, pin 1152 -> 1178, windowed items 1 and 9 rewritten) |

Already landed (do not redo): Track A documentation truth pass; Track B
arrival-dispatch fix + ReturnLumber; state-key lint + contract lint +
GOAP-GUIDE banner test + fast GOAP lint (was D5); generated
`docs/ai/goap-index.md`; `goap-cheatsheet.md`; `planner.explain()`;
readable golden diffs; action/goal templates.
