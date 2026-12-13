# garnet-building

Dynamic architectural building construction for [Garnet](https://github.com/garnet-engine).

`garnet-building` constructs variable-sized, variable-shaped, multi-story buildings
by combining procedural structural shells with high-detail instanced micro-props:

- **Wang-corner non-rectangular grids** — each story defines an arbitrary cell
  footprint supporting square, 45° chamfered, and smooth curved corners, L/T/U
  courtyard plans, verandas/porches, and round towers.
- **Planar 2D wall-opening subdivision & extrusion** — slices wall runs cleanly
  around doors, windows, and archways, extruding full wall thickness with
  recessed jambs, sills, headers, and exact prop sockets.
- **4-layer height-lerped architectural splatting** — encodes per-vertex RGBA
  material weights (with automatic waterline/ground weathering and under-eave
  shading) for `Garnet::Graphics::Materials3D.building_splat`.
- **Multi-story roofs, foundations, water stilts, and stairs** — generates
  flared Pacific/pagoda gables, hip, tiered gable, conical, and flat parapet
  roofs over arbitrary footprints, plus terrain-conforming stone plinths,
  over-water braced timber stilts, and stairs.
- **Deterministic socketed micro-prop composition** — populates window frames,
  doors, carved railings, awnings, gable finials, pillars, and lanterns from a
  theme's weighted prop catalog with per-socket overrides.
- **3D auto-tiled docks (`DockDocument` / `DockSolver`)** — compiles compact 2D
  ASCII dock grids (`.dock.json`) with 4-way cardinal bitmask auto-tiling into
  standard `garnet-building-v1` blueprints (planks oriented perpendicular to
  pier runs, interior plaza upgrades, water-edge curbs, mooring bollards,
  safety railings, corner posts/lanterns, beach stairs, and greedily merged
  walkable deck & stair surfaces).

## Usage

```crystal
require "garnet-building"

theme = Garnet::Building::BuildingTheme.from_json(File.read("baloa.btheme.json"))
doc = Garnet::Building::BuildingDocument.from_json(File.read("longhouse.building.json"))

built = Garnet::Building::BuildingSolver.build(
  doc,
  theme,
  height_sampler: ->(x : Float32, z : Float32) { sample_terrain(x, z) },
  water_y: 0.0_f32
)

# `built.wall_mesh`, `built.roof_mesh`, `built.floor_mesh` pair with
# `Garnet::Graphics::Materials3D.building_splat(...)`.
# `built.props` lists every socket-snapped micro-prop transform & asset path.
```

## Streaming rooms

A large settlement can load its facades, doors, floors and outdoor props
before loading furniture. Pass `defer_interior_props: true` to
`Garnet::Building.spawn`. The loader only resolves structural tiles and
outdoor dressing. A placement qualifies for deferral when it has the
`Prop` role, is marked `interior`, and has no door.

When the player approaches, call `Garnet::Building.furnish(world, root)`
with the same tile loader block. Each missing tile is resolved once and
attached at the original height on the appropriate floor. A failed load
can be retried. `Garnet::Building.unfurnish(world, root)` drops these
entities while preserving the building, its cutaway state and its doors.
Both calls are idempotent. The game chooses the load and unload distances
and owns any shared tile cache.
