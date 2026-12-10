# Map design: the left-to-right maps

This project's shipping maps are diagonal (`one_lane_map.tscn`,
`three_lane_map.tscn`: blue below, red above, lanes running corner to corner).
`tools/map_forge/` generates two new maps that keep the same element inventory and
the same 180-degree symmetry but lay the battle out **left to right** — blue base on
the left edge, red base on the right edge, a river running top-to-bottom down the
middle, and the lanes crossing it.

| Map | Scene | Size | Lanes |
|---|---|---|---|
| one lane | `map/maps/left_right_one_lane_map.tscn` | 1536 × 1024 | 1 (mid) |
| three lanes | `map/maps/left_right_three_lane_map.tscn` | 2112 × 1536 | top / mid / bot |

Both are generated, not hand-placed, and both are ordinary `.tscn` files: they use
`res://map/maps/base_map.gd`, `tiles/ground/*`, `tiles/walls/Walls`,
`tiles/trees/Trees`, `fog`, `lanes/*`, `buildings/<blue|red>/*` and
`zoom_out_sprite`, so the game, the editor dock (`addons/map_editor`) and the
in-game editor all treat them exactly like the shipping maps.

## Playing them

`ui/menus/new_game_menu.tscn` now offers four map checkboxes in one button group:
`3-lane`, `1-lane`, `1-lane (left vs right)` and `3-lane (left vs right)`;
`get_selected_map()` returns `left_right_one_lane_map` / `left_right_three_lane_map`
for the new pair. `map/map_manager.gd` needs no change — its `_resolve_map_scene()`
already falls back to `res://map/maps/<name>.tscn`, which is how a map the in-game
editor authors is found too. Nothing about these maps is special at runtime:
`spawns.gd`, `pathfind/navigation.gd`, conquest and the shop all read the same nodes
they read on the shipping maps.

## The rules the layout is built from

Sourced from MOBA reference material: the Liquipedia League of Legends and Dota 2
articles on map structure, lanes, base buildings and neutral camps
(liquipedia.org), and Wikipedia's articles on MOBA map design and on
Summoner's Rift (en.wikipedia.org/wiki/Summoner%27s_Rift). Quotes are paraphrased.

1. **Three lanes of comparable length, hugging the map edges**, each flanked by its
   own jungle. → `top` and `bot` run along the top and bottom edges; `mid` crosses
   the middle. `mid` is deliberately the shorter lane (in League of Legends mid is
   the fastest route to the enemy base), and `top`/`bot` are exact rotation twins of
   each other, so the two flanks are identical.
2. **A river perpendicular to the lanes that every lane must cross**, with the
   crossings as the chokepoints and roughly two ramps per lane pair. → a
   north-south river; each lane crosses it exactly once, and the crossing is paved
   as a bridge with a plaza on each bank (`plazas` + `deck` in
   `level_layout.gd`).
3. **Three towers per lane plus a gated core** (LoL: two tier-1 towers and one
   tier-2/tier-3 tower guarding the lane, then the inhibitor/barracks, then the
   nexus inside the base walls). → expressed here as what the engine actually has
   (`castle`, `barrack`, `tower`): two towers per lane per team, the `_2` tower
   guarding the own-base gate and the `_1` forward tower short of the river;
   barracks behind the gate; the castle in the base centre behind a wall perimeter
   (`base_rects`).
4. **Forward towers sit at about 0.42 and 0.58 of the lane length.** → towers are
   placed by `t` along the lane polyline (own gate tower at `t ≈ 0.10`, forward
   tower at `t ≈ 0.42`) and an `offset` across it, so a tower stands beside its own
   road instead of in it.
5. **Barracks behind the lane's last tower, castle in the base centre.** → the
   castle is on the lane's centre axis, barracks between it and the base gate.
6. **Neutral camps in jungle clearings off the lanes: a safe pair near own base, a
   contested pair near the river, the largest camp river-side; the nearest camp
   within a second or so of walking from the lane edge.** → `mine` and
   `lumbermill` in own jungle, `blacksmith` and `camp` on the contested flank,
   `outpost` right beside the river bank, each in a paved `plaza` inside a `jungle`
   blob.
7. **One large objective in or beside the river, smaller ones at the crossings.**
   → the `outpost` camp sits on the bank at the mid crossing; the mid bridgehead is
   the largest plaza on the map.
8. **Outposts at the outer edge of the top/bot jungle.** → the mirrored pairs at the
   map corners are jungle blobs and the corner camps, so the flanks have their own
   camp clusters.
9. **Lane corridors 3–4 units wide; jungle ramps 1–2 units wide with a parallel
   fallback along the road.** → a paved lane corridor is 140px (2.2 × the 64px
   gameplay cell) and the *walkable* corridor inside it is never narrower than one
   full cell: a wall stands no closer than 96px to a lane centreline, a building
   blocks the 64px cell its position falls in, which is why the towers stand 136px
   off their own road and the mid barrack stands beside its gate instead of on the
   lane. A jungle trail (`trails`) is ~18px, and every trail starts and ends on a
   road so the fallback exists. Deliberately narrower than the reference guidance:
   3–4 unit-wide roads, with this game's units much smaller than a gameplay cell,
   render as the blank paved bands that made the first draft look like a parking lot.
10. **Jungle trails connect lane pairs diagonally** (the gank route). → three-lane
    map: top→mid and mid→bot diagonals on each side, plus a river-bank road that
    links the three bridgeheads.
11. **Time from crossing the river to the first enemy tower should be short
    (10–15 s), and to the enemy barracks much longer (≤45 s).** → the forward tower
    of the enemy's lane stands ~200px past the crossing and the barracks sit behind
    their own gate, so the first fight is at the crossing and a dive on the barracks
    means walking the whole lane. The forge reports each lane's length, whether its
    gates connect, and its narrowest free corridor, so the pacing claim is a
    measurable thing rather than an intention.
12. **Fairness is verified by overlaying the map rotated 180°.** → the generator
    never authors the red side: every building, lane, wall run, trail, grove and
    plaza is authored once on the blue side and emitted with its rotation twin
    (`rotate_point` / `rotate_polyline` / `rotate_rect` for level geometry,
    `TileBrush.mirrored_cell` for painted cells), so symmetry is a property of the
    construction. `verify()` then measures it anyway: it counts painted cells whose
    180-degree twin is missing on the same layer, and it flood-fills the walkable
    grid from each lane's own spawn gate to the enemy gate.

## What this engine cannot express

Shotcaller has no notion of height, elevation, line-of-sight obstruction, bushes or
minion waves. Two MOBA rules therefore translate rather than copy:

- **"Ramps are elevated, the river is low"** becomes a water band plus chokepoints:
  the river is a 56–60px Water band with mud banks and only paved crossings, and the
  wall stubs beside each crossing make the crossing the narrow place it would be.
- **"Towers shoot first"** is not a map property here — `tower` is a building with
  the same combat behaviour as any other building. The layout can only place towers
  where a MOBA puts them; the engine decides what they do.

## What the shipping map actually contains (measured)

Every proportion the forge aims at came from counting the committed map's own cells,
not from guessing: `map_lab.tscn --inspect res://map/maps/three_lane_map.tscn` walks
each `TileMapLayer` and prints per-source cell counts. For `three_lane_map.tscn`
(2112 × 2112, ground layers at 8px cells, `Ground` layer holding 74,529 cells):

| Texture | Cells | Share of the ground |
|---|---|---|
| Ground (base dirt) | 74,529 | 100% (it is the fill every ground layer starts from) |
| Grass | 27,167 | 36% |
| Grass Dark | 22,100 | 30% |
| Paved total | 21,044 | 28% (Brick 11,929 + Brick Square 7,279 + Brick Old 1,836) |
| Water | 2,386 | 3.2% |
| Mud | 1,129 | 1.5% |
| Walls | 92 | 46 blue-side, 46 red-side (source 0 ↔ source 1) |
| Trees | 2,175 | 100% of them source 0 — the 32×48 cluster sprite |

The three-lane forgery lands close to those shares: 21,438 Grass cells (36.5%), 17,728
Grass Dark (30.2%), 19,085 paved (32.5% — its lanes have the same length in a smaller
map), 2,746 mud (4.7%), 1,324 water (2.3%), 2,108 Trees, 34 Walls. The one-lane forgery
runs proportionally more forest than the shipping map (12,360 Grass against 12,796 Grass
Dark), because a 1536 × 1024 map has more edge per acre, and border growth is most of a
small map.

Two things fell out of the same measurement that changed how the generator is written:

- **The shipping maps are not perfectly mirrored.** Their own symmetry columns show
  1,576 of 2,175 tree cells and 10 of 92 wall cells matching a geometric 180° rotation;
  the rest match only under the *tile* mirror. A hand-made map gets away with this.
  A generated one should not, so `verify()` requires zero unmirrored cells, and the
  test pins it: the forged maps are more symmetric than the ones they were modelled on.
- **Walls mirror as a span, not as a cell.** A wall run's twin is the whole run rotated
  (`rotate_cell`) with the team source swapped (blue 0 ↔ red 1), which is why
  `verify()` uses two different mirror rules — `TileBrush.mirrored_cell` for painted
  decoration, `rotate_cell` for walls, buildings and base rings.

## How the forge makes it look hand-made

Three things do the work:

1. **The tile grammar is learned, not invented.** `tile_rules.gd` walks the shipping
   maps' own `TileMapLayer` cells and records, for each (layer, tile source,
   neighbour mask), which atlas tiles the author actually used. A road built from
   those tables comes out with the shipping maps' own variegated
   Brick / Brick Old / Brick Square mix (their roads measure roughly 9.8 : 7.9 : 5.0
   in those three textures, measured from their rendered tiles), a grove stays mostly
   one species because the shipping maps do exactly that — their whole Trees layer is
   2,175 cells of source 0, the 32×48 cluster sprite, and mixing in species they never
   used is what makes a generated forest read as scattered bushes on a flat floor —
   and a wall gets the correct corner and end pieces, with no manual autotile
   bookkeeping anywhere.
2. **Negative space is the primary data.** Ground fills the whole region and every
   other texture is a subtract: lanes, trails, river, plazas, base compounds and
   building footprints are carved out of jungle and border growth. Authoring each
   texture as its own positive region is how generated maps end up looking inverted
   (forest everywhere with a road painted on top).
3. **Painting is two-pass.** A region's cell *set* is built first and symmetrically;
   only then is each cell's tile chosen from the masks of the finished set. Choosing
   tiles while painting would make a cell's tile depend on paint order, which makes
   a mirrored map tile differently on each side, and would also lose the rounded blob
   edges autotiling produces.

Noise is a deterministic hash of a cell's patch (`LevelLayout.patch`), not rng
draws, for two reasons: the same cell asked about twice must get the same answer, and
patch-sized variation is what makes paving patches, courtyards and jungle clearings
look laid rather than scattered.

## Making the maps: from an agent's standpoint

Three ways to change a map in this project, and what each is actually good for.

| Method | Good for | Problems for an agent |
|---|---|---|
| **Godot editor dock** (`addons/map_editor`, `map_editor_plugin.gd`) | Human authoring: clicking tiles and dragging buildings, immediate visual feedback, autotile handling for free. | Click-driven: no headless path, no way to place 20,000 cells or to express "this whole side is the rotation of that side". Not scriptable from a test. |
| **In-game runtime editor** (`map/editor/`) | Playtesting a map in the same frame you edit it; the runtime placement code (`map/editor/*`, `TileBrush`) is exactly the contract a map must satisfy. | Also click-driven, and its store (`map/editor/map_store.gd`) can only write `user://maps/`, so a map made there is a player-local file, not a repo file. |
| **Direct `.tscn` text editing** | Scalars and small geometry: `size`, `camera_limit`, `zoom_limit`, `neutrals`, a building `position`, a `Line2D` `points` list. | The tile layers are stored as `tile_map_data`, a base64 `PackedByteArray` per layer. Hand-writing it silently breaks autotiling, peering and collision, and a diff of it is unreadable. It is the fastest way to make a map that loads and plays badly. |

**Verdict:** for an agent, programmatic generation through Godot's own APIs wins —
specifically a generator that subclasses the editor's own scaffold
(`addons/map_editor/map_scaffold.gd`) and reuses `TileBrush` cell math,
`BuildingLogic` metadata and `MapValidator`'s contract. That is what
`tools/map_forge/` is: the two editors' click paths and the generator share one
skeleton, so a forged map is structurally the same kind of scene either editor
saves, opens in both for hand-polishing, and is checkable by the validator the
editors themselves run. The right split is the one the editors already imply:
**generate the level, then hand-tune the handful of scalars and positions** that
direct `.tscn` editing is genuinely good at.

## Reproducing and testing

```bash
./tools/map_forge/run_map_forge.sh [godot] --maps one,three   # writes map/maps/*.tscn + QA report
./tools/map_forge/run_map_forge.sh [godot] --rules            # dump the learned tile grammar
godot --headless --path . res://tools/map_forge/map_lab.tscn -- \
	--preview res://map/maps/left_right_three_lane_map.tscn .map-preview/lr.png
godot --headless --path . res://tools/map_forge/map_lab.tscn -- \
	--preview res://map/maps/left_right_three_lane_map.tscn .map-preview/lr.png --annotate
godot --headless --path . res://tools/map_forge/map_lab.tscn -- \
	--inspect res://map/maps/three_lane_map.tscn            # the measurements above
godot --headless --path . res://tools/map_forge/map_lab.tscn -- --sheets  # the atlas sources it reads
godot --headless --path . res://game.tscn -- --smoke --smoke-ticks=300 \
	--smoke-map=left_right_three_lane_map     # 300 ticks of the REAL game on the new map
```

`--preview` needs the full `.tscn` path, and `--annotate` draws the lane polylines,
spawn gates, building markers and river crossings over the same render, which is how
a layout claim gets checked against the picture instead of against the report.
`.map-preview/` is scratch and gitignored.

`tests/debug_map.gd` gained `--smoke-map=NAME` for that last command: without it the
boot smoke and the golden replay still play `three_lane_map`, exactly as before, so
nothing about the suite's baseline moved.

`tests/unit/test_map_forge.gd` (146 assertions) covers the parts that should not be
allowed to drift: a forged map passes `MapValidator` with no errors, forging the same
spec twice produces the identical cell signature, blue and red building inventories are
rotation twins with the lane names swapped (`top`↔`bot`), painted coverage per layer is
closed under `TileBrush.mirrored_cell` (Walls under the span mirror, with the team
source swapped), no lane corridor is blocked by a Walls cell or a building, no painted
cell falls back to the `none` tier of the learned grammar, the layout specs author only
the blue half of the map, and the new game menu offers all four maps as scenes that
exist.

## What each draft got wrong

Each iteration was judged by rendering the map to a PNG (`map_lab.tscn --preview`) and
comparing it to a render of the shipping map. Six defects showed up only in the picture,
and each one is now a rule in the generator rather than a constant somebody tuned:

1. **Paving the whole base compound.** Both halves read as one continuous floor. Now
   `BASE_BAND` paves a ring just inside the wall, `BUILDING_PAD` paves only under a
   building, and the middle of a base is grass — which is where the shipping maps put
   their 92 wall cells: lining a compound, not floating in a field.
2. **Mud ribbons instead of mud patches.** A 30px trail half-width and a 32px river bank
   painted fat orange wedges along every route. The shipping maps spend 1.5% of their
   ground on mud, so a trail is 9px half-width and a bank 10px.
3. **Grass Dark painted over whole groves.** It is the shadow under a canopy, so it is
   derived from the Trees cells (`_canopy_cells`: a 24px tree cell shades its 3×3 of 8px
   ground cells) and thinned by `CANOPY_SPECKLE`, not painted wherever a jungle blob
   happened to be.
4. **No interior forest.** A 116px tree exclusion around every building, 96px around
   every lane, and `fields` wider than the groves that contained them carved the jungle
   away, so trees survived only as a rim on the map edge. Buildings clear 48px, a
   clearing is smaller than the grove it sits in, and groves are placed on the ground
   the lanes do not cross.
5. **A gate pinched to one cell.** `barrack_mid` stood on the mid lane's centreline and
   blocked its own 64px cell in its own gate, and towers 104px off their road put the
   edge of their cell inside the lane corridor. Structures that stand beside a road now
   stand 136px off it, and the corridor measures itself in the QA report.
6. **Asymmetric decoration.** A disc or blob sampled onto a grid is not its own mirror
   twin, because a TileMap layer's mirror axis sits half a cell off the map centre.
   Every cell set is closed under `TileBrush.mirrored_cell` before it is painted — which
   is what makes `verify()` able to report zero unmirrored cells.

## Known deviations

- The three-lane map is 2112 × **1536**, not the shipping map's 2112 × 2112: a
  landscape frame suits a left-to-right layout, and `zoom_limit.x` is 0.38 so the
  initial camera shows the whole battlefield at a readable scale (the shipping map
  uses 0.30). A 2112 × 2112 variant would be needed to compare per-lane lengths
  against the shipping map directly.
- `camera_limit` is half the map size and `zoom_limit.x ≈ 600 / map height`, which is
  the convention the shipping maps follow (`CraftyCamera.map_loaded` starts the camera
  at `map.mid` with `zoom_limit.x`).
- A forged map is not *finished* the way a hand-made map is: the bridgeheads, wall
  funnels and grove placement are laid out by rules, and the last 5% of polish (a
  particular tree here, a broken wall there) is what opening it in either editor is
  for.
