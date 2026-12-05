# map/

Tile-map battlefields and everything that populates them.

- `maps/` — the playable map scenes (`three_lane_map.tscn` is the battle
  map). A map scene must expose `size`, `camera_limit`, `zoom_limit`,
  `lanes`, and `buildings/<team>/<building>` nodes — `map_manager.gd` and
  `spawns.gd` read them by path.
- `map_manager.gd` — instantiates maps, creates the unit/projectile/block
  containers, sets up buildings and lanes. Map-ready flows THROUGH the
  minimap UI (`ui/minimap.gd`) — headless runs rely on the
  `DisplayServer.get_name() == "headless"` guard there; do not remove it.
- `spawns.gd` — spawn timers, cemetery recycling, camp/lumberjack hiring.
  `camp_hire` pools team gold and refuses the hire when insufficient;
  `lumberjack_hire` splits the cost the same way but has NO affordability
  check (can drive leaders negative — do not assume a gate exists).
  Regression-tested in `tests/unit/test_spawns.gd`.
- `pathfind/` — jump-point pathfinding (the `Finder` autoload).
- `tool/mirror_tiles.gd` — @tool map-editor TileMap (mirror painting).
  Its coordinate math is regression-tested against production methods in
  `tests/unit/test_mirror_tiles.gd`.
- `../addons/map_editor/` — editor plugin (enable it in Project Settings →
  Plugins): a dock with **New map scene** (scaffolds a contract-satisfying
  map — `tiles/ground` carrying one TileMapLayer per ground texture (`Ground`,
  `Grass`, `Grass Dark`, `Mud`, `Brick Old`, `Brick`, `Brick Square`, `Water`,
  all sharing the shipping maps' one ground TileSet) plus `tiles/walls/Walls` and
  `tiles/trees/Trees`,
  fog, `buildings/<team>/<building>`, a default `mid` lane, `closest_tree`
  markers, each building animated in its team color), **Validate open map** (checks the runtime contract that
  `map_manager.gd`/`spawns.gd` read by path, including building `subtype`
  matching a lane), **Paint tiles** (canvas mode: the layer to paint is chosen
  from a dropdown that lists the map's own layers in its draw order; each ground
  layer's tile picker holds only the ONE tile set — one `TileSetAtlasSource`, one
  texture — that layer is **named after** (`Mud` paints mud tiles, `Brick Square`
  brick-square tiles, `Grass Dark` the source the TileSet calls `Dark Grass`),
  while `Walls` and `Trees` keep their whole TileSet because Walls' sources ARE the
  two teams — `DECISIONS.md` D20; that picker is the same control in both editors
  (`addons/map_editor/tile_picker.gd`) and opens as a **preview grid three tiles
  wide**, one 64px preview per tile, the rest of the atlas scrolling inside the
  popup (`DECISIONS.md` D21); a layer named after nothing in its TileSet reads
  "no tiles" and says what to rename it to, while a layer with no TileSet at all says
  that instead, and in both cases a click refuses out loud rather than erasing), and Move
  up / Move down reorder a ground layer, one Ctrl+Z step each), and **Draw lanes**
  (canvas mode: left-click adds
  tile-snapped points to the selected lane, Escape exits, "New lane" adds a
  `lane_N` line — all undoable). Scaffold, validator, and lane logic are
  editor-free RefCounted code, regression-tested in
  `tests/unit/test_map_editor.gd` / `test_lane_logic.gd` /
  `test_map_loader.gd`.
- `editor/` — the **runtime** map editor (M4, M5, M6, M7): `map_editor.tscn` with
  `map_editor.gd` / `editor_ui.gd` / `editor_camera.gd` / `lane_overlay.gd` /
  `map_store.gd`, opened by the main menu's **Map editor** button. It is a
  scene, not an EditorPlugin: it rebuilds what the dock gets from the editor
  (`UndoRedo.new()`, its own `Camera2D`, a lane overlay, viewport→world math)
  on top of the same editor-free logic (`lane_logic` / `building_logic` /
  `tile_brush_logic` / `map_scaffold` / `map_validator`). Authored maps are
  saved by `map_store.gd` into **`user://maps/<name>.tscn`** — never
  `res://`, which is read-only in exported builds — and Play hands the saved
  map to `game.gd` through WorldState's `pending_map` (player blue vs enemy
  red). Tile strokes write their mirrored twins like the dock ("Mirror paint"
  toggle, default on; off paints only where clicked so asymmetric maps are
  authorable).
  **Layout (M6):** a four-button panel sits at the **top-right** and picks the
  mode — **Lanes (1)**, **Buildings (2)**, **Map (3)**, **Tiles (4)** — with the
  main-row number keys as the same shortcut; the editor **boots into Map mode**,
  Escape or re-pressing the lit mode (button or key) exits to no tool, and
  opening/creating a map keeps Map mode while an active tool mode drops. The
  left panel shows **only the active mode's controls** (Lanes: lane dropdown +
  New lane; Buildings: building + team dropdowns; Map: map dropdown,
  Open/Refresh/New, name entry, Save/Delete/Validate/Play, Exit; Tiles: Mirror
  paint, layer dropdown with Move layer up/down, block, tile pickers — and the
  picker offers only the selected layer's own tile set, the one its name answers
  to, so entering Tiles mode logs which set that is; clicking it opens a preview
  grid **three tiles wide** in its own popup, which is the one transient exception
  to the no-scroll rule) and never
  scrolls — Undo/Redo and the log
  are always visible, and the log is the **only** scrolling region in the panel (so the
  mouse wheel over it scrolls the log, over the map it zooms).
  **Move = right-click drag (M6):** in Lanes mode a right-press grabs the nearest
  **lane point** and drags it, in Buildings mode the nearest **building**
  (pre-placed ones included) measured against its **selection footprint** — the
  `collisions/select` circle the game itself click-selects with (filled by
  `Collisions.setup()` on map open and on placement), so right-clicking the
  visible body of a zoomed-in building grabs it, and a press that reaches nothing
  logs how far off it was. Each drag is one undo step, snaps the origin to the
  64px grid and is position-only (names, teams, subtypes and point counts never
  change); a grab with no motion leaves no history entry. Left-click keeps
  adding lane points / placing buildings; Tiles keeps left-paint / right-erase.
  **Tiles = which layer, and in what order (M7):** the Tiles panel's dropdown
  lists the map's OWN paintable layers — `tiles/ground`'s `TileMapLayer` children
  in tree order, then `Walls`, then `Trees` — and a stroke paints the selected
  one. Godot draws a container's children in tree order, so that list **is** the
  map's draw order, and "Move layer up / Move layer down" changes it for a ground
  layer (`move_child` among `tiles/ground`'s children, one undo step, refused at
  either end and on the two contract layers). `PackedScene` saves the tree order,
  so a reordered map reloads reordered — no extra field anywhere to keep in sync.
  The list is rebuilt from the tree whenever the tree changes under the editor —
  the editor's own Ctrl+Z / Ctrl+Y of a Move, a hand reorder of the layer in the
  Godot Scene tree dock, or a different scene being edited — because the dock
  watches `tiles/ground`'s `child_order_changed` signal. And a greyed Move button
  is explained in the log when the selection lands (a disabled button cannot
  report anything itself), so "it cannot move" is never just a dimmed control.
  All eight ground layers share the shipping maps' one ground TileSet, so any of
  them can paint any ground tile; the split is about what covers what, not about
  restricting palettes (`DECISIONS.md` D19). Layers are not added or removed by
  the editors.
  **Team color (buildings):** every building shows its team color — the
  `sprites/body` animation swap this project uses (`"default"` = blue, `"red"`,
  `"neutral"`) — applied by the scaffold on New map and re-derived from each
  building's saved `team` whenever the editor installs a map. Sprite overrides
  inside a building instance do not survive the save (`DECISIONS.md` D18), so
  `team` on the instance root is the durable truth; the game recolors the same
  way when a map boots.
  The store and the tool behaviors are regression-tested in
  `tests/unit/test_map_store.gd` / `test_map_editor_tools.gd`; windowed feel and
  layout are manual checks (`plans/M4.md`, `plans/M5.md`, `plans/M6.md`,
  `plans/M7.md`).
- `map_manager.gd` resolves maps generically: preloaded shipping maps by var,
  then `res://map/maps/<name>.tscn`, then `user://maps/<name>.tscn`, and a
  full `res://`/`user://` path directly (the shipping path wins when a name
  exists in both) — so plugin- and runtime-authored maps load by name
  (`current_map = "my_map"`) or by path. Resolution is covered by
  `tests/unit/test_map_loader.gd`; booting a new map end-to-end is a manual
  check.
