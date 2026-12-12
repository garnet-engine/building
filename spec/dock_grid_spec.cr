require "spec"
require "../src/garnet-building"

private alias B = Garnet::Building

private def sample_dock_palette : B::DockPalette
  B::DockPalette.new(
    deck: "pieces/dock_deck.glb",
    plaza: "pieces/dock_plaza.glb",
    edge_curb: "pieces/dock_edge_curb.glb",
    edge_bollard: "pieces/dock_edge_bollard.glb",
    edge_railing: "pieces/dock_edge_railing.glb",
    corner_post: "pieces/dock_corner_post.glb",
    corner_lantern: "pieces/dock_corner_lantern.glb",
    stairs: "pieces/dock_stairs.glb",
  )
end

describe "Garnet::Building 3D Tiled Dock System" do
  it "parses compact ASCII dock grids and computes 4-way cardinal connectivity masks" do
    grid = B::DockGrid.from_rows([
      ".S.",
      "###",
      ".B.",
    ])

    grid.width.should eq(3)
    grid.depth.should eq(3)
    grid.cell(1, 0).stairs_auto?.should be_true
    grid.cell(1, 1).deck?.should be_true
    grid.cell(1, 2).bollard?.should be_true
    grid.cell(0, 0).empty?.should be_true

    # Center cell (1,1) connects on all 4 cardinal sides (N=stairs, E=deck, S=bollard, W=deck)
    grid.neighbor_mask(1, 1).should eq(0x0F_u8)
    # Deck-only mask excludes the stair cell to the north
    grid.deck_neighbor_mask(1, 1).should eq(B::DockGrid::BIT_E | B::DockGrid::BIT_S | B::DockGrid::BIT_W)
  end

  it "auto-tiles contiguous piers, plazas, open edges, corner posts, lanterns, and beach stairs" do
    doc = B::DockDocument.new(
      id: "harbor_pier",
      tile_size: 4.0_f32,
      deck_elevation: 0.0_f32,
      stair_drop: 0.95_f32,
      palette: sample_dock_palette,
      rows: [
        "..S..",
        "#####",
        "#####",
        "#####",
        "..B..",
        "..L..",
      ],
      open_edges: [B::DockOpenEdge.new(0, 2, "west")],
    )

    bp = B::DockSolver.to_blueprint(doc)
    bp.id.should eq("harbor_pier")
    bp.floors.size.should eq(1)
    floor = bp.floors.first

    # Center of the 3x5 plaza (col 2, row 2) has all 4 deck neighbors -> upgrades to plaza tile
    plaza_tiles = floor.tiles.select { |tile| tile.tile_id == B::DockSolver::TILE_PLAZA }
    plaza_tiles.map(&.id).should contain("deck_2_2")

    # N-S finger pier cells (col 2, rows 4 and 5) rotate planks 90 deg perpendicular to travel
    pier_b = floor.tiles.find { |tile| tile.id == "deck_2_4" } || fail("Missing deck_2_4")
    pier_b.yaw_deg.should eq(90_f32)

    # Bollard cell (2, 4) gets bollard edges on open East & West sides only (North & South are connected)
    b_edges = floor.tiles.select(&.id.starts_with?("edge_2_4_"))
    b_edges.size.should eq(2)
    b_edges.all? { |tile| tile.tile_id == B::DockSolver::TILE_EDGE_BOLLARD }.should be_true

    # Pier-head Lantern cell (2, 5) has convex outer SE & SW corners -> 1 lantern + 1 corner post
    lanterns = floor.tiles.select { |tile| tile.tile_id == B::DockSolver::TILE_CORNER_LANTERN }
    lanterns.size.should eq(1)
    lanterns.first.id.should start_with("lantern_2_5_")

    # Open edge at (0, 2, "west") suppresses edge curb on west side of (0, 2)
    floor.tiles.any? { |tile| tile.id == "edge_0_2_west" }.should be_false

    # Auto stairs at (2, 0) connect to deck at (2, 1) -> descends North (yaw 180 deg)
    stairs = floor.tiles.find(&.role.dock_stairs?) || fail("Missing dock stairs")
    stairs.yaw_deg.should eq(B::Facing::North.yaw_deg)
  end

  it "merges contiguous dock cells into minimal WalkSurface rects plus sloped stair ramps" do
    doc = B::DockDocument.new(
      id: "t_pier",
      tile_size: 4.0_f32,
      deck_elevation: 0.0_f32,
      stair_drop: 1.0_f32,
      palette: sample_dock_palette,
      rows: [
        ".S.",
        "###",
        ".#.",
        ".#.",
      ],
    )

    surfaces = B::DockSolver.walk_surfaces(doc)
    flat = surfaces.reject(&.stairs?)
    ramps = surfaces.select(&.stairs?)

    # 3x1 top bar + 1x2 stem = 2 merged flat rectangles (instead of 5 individual cells)
    flat.size.should eq(2)
    ramps.size.should eq(1)
    ramps.first.slope_z.should be_close(-0.25_f32, 0.001_f32)
    ramps.first.yaw_deg.should eq(B::Facing::North.yaw_deg)
  end

  it "emits railing barriers only on open outer edges of Railed cells and spawns via Garnet::Building.spawn" do
    doc = B::DockDocument.new(
      id: "railed_walk",
      tile_size: 4.0_f32,
      palette: sample_dock_palette,
      rows: [
        "RR",
      ],
    )

    barriers = B::DockSolver.railing_barriers(doc)
    # Two adjacent Railed cells share their interior seam -> 6 outer edges total
    barriers.size.should eq(6)

    # Round-trip JSON + spawn into ECS world
    parsed = B::DockDocument.from_json(doc.to_json)
    bp = B::DockSolver.to_blueprint(parsed)
    world = Garnet::World.new
    positions = Garnet::Graphics::Stream(Float32).new([0_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 0_f32, 0_f32, 1_f32])
    indices = Garnet::Graphics::Stream(UInt32).new([0_u32, 1_u32, 2_u32])
    mesh = Garnet::Graphics::Mesh3D.new(positions, indices)
    draw = Garnet::Graphics::Draw3D.new(mesh, material: Garnet::Graphics::Material3D.new)
    root = B.spawn(world, bp) { |_| B::TileAsset.new([draw]) }
    root[B::Components::Building].floor_entities.size.should eq(1)
    world.close
  end
end
