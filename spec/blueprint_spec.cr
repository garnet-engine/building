require "spec"
require "../src/garnet-building"

private def dummy_draw(color : Garnet::Color = Garnet::Color::WHITE) : Garnet::Graphics::Draw3D
  positions = Garnet::Graphics::Stream(Float32).new([
    0_f32, 0_f32, 0_f32,
    1_f32, 0_f32, 0_f32,
    0_f32, 1_f32, 0_f32,
  ])
  indices = Garnet::Graphics::Stream(UInt32).new([0_u32, 1_u32, 2_u32])
  mesh = Garnet::Graphics::Mesh3D.new(positions, indices)
  Garnet::Graphics::Draw3D.new(mesh, material: Garnet::Graphics::Material3D.new(tint: color))
end

private def find_wall(floor_ent : Garnet::Entity, normal : Garnet::Math::Vec3) : Garnet::Entity
  floor_ent.children.find! do |child|
    seg = child[Garnet::Building::Components::BuildingSegment]?
    seg && seg.role.wall? && seg.outward_normal == normal
  end
end

private def sample_l_shaped_blueprint : Garnet::Building::Blueprint
  builder = Garnet::Building::BlueprintBuilder.new("l_cottage", tile_size: 2.0_f32)
  builder.tile("floor_tile", Garnet::Building::SegmentRole::FloorSlab, "pieces/floor_slab.glb", walkable: true)
  builder.tile("wall_solid", Garnet::Building::SegmentRole::Wall, "pieces/wall_solid.glb", stub_glb: "pieces/wall_solid_stub.glb")
  builder.tile("wall_no_stub", Garnet::Building::SegmentRole::Wall, "pieces/wall_window.glb")
  builder.tile("door_wood", Garnet::Building::SegmentRole::DoorLeaf, "pieces/door_wood.glb", pass_through: true)
  builder.tile("roof_hip", Garnet::Building::SegmentRole::Roof, "pieces/roof_hip.glb")

  builder.floor(0, 0.0_f32, 3.0_f32) do |floor|
    floor.cell(0, 0, room_id: "hall")
    floor.cell(1, 0, room_id: "kitchen")
    floor.cell(0, 1, room_id: "entry")
    floor.place("f0_slab", "floor_tile", Garnet::Building::SegmentRole::FloorSlab, 1_f32, 0_f32, 1_f32)
    floor.place("f0_wall_south", "wall_solid", Garnet::Building::SegmentRole::Wall, 1_f32, 0_f32, 4_f32,
      facing: Garnet::Building::Facing::South, room_id: "entry")
    floor.place("f0_wall_east", "wall_no_stub", Garnet::Building::SegmentRole::Wall, 4_f32, 0_f32, 1_f32,
      facing: Garnet::Building::Facing::East, room_id: "kitchen")
    floor.place("f0_wall_north", "wall_solid", Garnet::Building::SegmentRole::Wall, 1_f32, 0_f32, 0_f32,
      facing: Garnet::Building::Facing::North, room_id: "hall")
    floor.place("f0_wall_west", "wall_solid", Garnet::Building::SegmentRole::Wall, 0_f32, 0_f32, 1_f32,
      facing: Garnet::Building::Facing::West, room_id: "hall")
    floor.place("f0_front_door", "door_wood", Garnet::Building::SegmentRole::DoorLeaf, 0.5_f32, 0_f32, 4_f32,
      facing: Garnet::Building::Facing::South,
      door: Garnet::Building::DoorSpec.new("front_door", open_angle_deg: 90_f32, swing_inward: true))
  end

  builder.floor(1, 3.0_f32, 3.0_f32) do |floor|
    floor.cell(0, 0, room_id: "bedroom")
    floor.cell(1, 0, room_id: "study")
    floor.place("f1_slab", "floor_tile", Garnet::Building::SegmentRole::FloorSlab, 1_f32, 3_f32, 1_f32)
    floor.place("f1_wall_south", "wall_solid", Garnet::Building::SegmentRole::Wall, 1_f32, 3_f32, 2_f32,
      facing: Garnet::Building::Facing::South, room_id: "bedroom")
    floor.place("f1_wall_north", "wall_solid", Garnet::Building::SegmentRole::Wall, 1_f32, 3_f32, 0_f32,
      facing: Garnet::Building::Facing::North, room_id: "bedroom")
  end

  builder.roof(6.0_f32) do |roof|
    roof.place("roof_main", "roof_hip", 2_f32, 6_f32, 1_f32)
  end

  builder.build
end

describe Garnet::Building do
  it "streams interior props independently of the shell, doors and outdoor props" do
    world = Garnet::World.new
    plan = Garnet::Building::BlueprintBuilder.new("inn")
    plan.tile("sign", :prop, "sign.glb")
    plan.tile("stool", :prop, "stool.glb")
    plan.floor(1, 3, 3) do |floor|
      floor.place("street", "sign", :prop, 2, 5, 1)
      floor.place("seat", "stool", :prop, 0, 3.2, 2, interior: true, yaw_deg: 90)
      floor.place("bar", "stool", :prop, 0, 3.2, 3, interior: true)
    end
    loaded = [] of String
    tile = Garnet::Building::TileAsset.new([dummy_draw])
    root = Garnet::Building.spawn(world, plan.build, defer_interior_props: true) do |piece|
      loaded << piece.id
      tile
    end
    loaded.should eq(["sign"])
    floor = root[Garnet::Building::Components::Building].floor_entities.first
    sign = floor.children.first
    2.times do
      Garnet::Building.furnish(world, root) do |piece|
        loaded << piece.id
        tile
      end
    end
    loaded.should eq(["sign", "stool"])
    floor.children.size.should eq(3)
    seat = floor.children.last
    seat[Garnet::Scene::Components::Transform3D].position.y.should be_close(0.2, 0.001)
    seat[Garnet::Building::Components::BuildingSegment].interior?.should be_true
    Garnet::Building.unfurnish(world, root)
    seat.dead?.should be_true
    floor.children.to_a.should eq([sign])
    Garnet::Building.furnish(world, root) { |_| tile }
    floor.children.size.should eq(3)
  end

  it "serializes and queries variably shaped L-footprint blueprints cleanly" do
    bp = sample_l_shaped_blueprint
    roundtrip = Garnet::Building::Blueprint.from_json(bp.to_json)

    roundtrip.version.should eq(Garnet::Building::Blueprint::CONTRACT_VERSION)
    roundtrip.id.should eq("l_cottage")
    roundtrip.floors.size.should eq(2)
    roundtrip.roof.should_not be_nil

    f0 = roundtrip.floor_at(Garnet::Math::Vec3.new(1.0_f32, 0.5_f32, 3.0_f32))
    f0.try(&.index).should eq(0)
    f0.try(&.room_at(1.0_f32, 3.0_f32)).should eq("entry")

    roundtrip.floor_at(Garnet::Math::Vec3.new(3.0_f32, 0.5_f32, 3.0_f32)).should be_nil

    f1 = roundtrip.floor_at(Garnet::Math::Vec3.new(3.0_f32, 3.5_f32, 1.0_f32))
    f1.try(&.index).should eq(1)
    f1.try(&.room_at(3.0_f32, 1.0_f32)).should eq("study")
  end

  it "fades roofs, upper floors, and camera-facing walls in CompleteFade mode" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    full_draw = dummy_draw(Garnet::Color::WHITE)
    stub_draw = dummy_draw(Garnet::Color::GRAY)

    building = Garnet::Building.spawn(
      world, sample_l_shaped_blueprint,
      cutaway: Garnet::Building::Components::BuildingCutaway.new(
        wall_mode: Garnet::Building::CutawayMode::CompleteFade,
        fade_speed: 10.0_f32,
      )
    ) do |defn|
      Garnet::Building::TileAsset.new([full_draw], defn.stub_glb ? [stub_draw] : nil)
    end

    world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(0.9_f32),
      Garnet::Scene::Components::Transform3D.new(10_f32, 8_f32, 12_f32),
    )

    player = world.spawn(
      Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(3_f32, 0.5_f32, 3_f32),
    )

    plugin.step(world, 0.5_f32)
    bcomp = building[Garnet::Building::Components::Building]
    roof_ent = bcomp.roof_entity || raise "Expected roof entity"
    bcomp.active_floor.should be_nil
    roof_ent[Garnet::Scene::Components::Visibility].visible?.should be_true
    bcomp.floor_entities[1][Garnet::Scene::Components::Visibility].visible?.should be_true

    # Walk inside Floor 0
    player << Garnet::Scene::Components::Transform3D.new(1.0_f32, 0.5_f32, 1.0_f32)
    plugin.step(world, 0.05_f32)
    building[Garnet::Building::Components::Building].active_floor.should eq(0)
    roof_ent[Garnet::Building::Components::RoofLayer].current_opacity.should be_close(0.5_f32, 1e-3_f32)

    plugin.step(world, 0.2_f32)
    roof_ent[Garnet::Scene::Components::Visibility].visible?.should be_false
    bcomp.floor_entities[1][Garnet::Scene::Components::Visibility].visible?.should be_false
    bcomp.floor_entities[0][Garnet::Scene::Components::Visibility].visible?.should be_true

    south = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32))
    east = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32))
    north = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(0_f32, 0_f32, -1_f32))
    west = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(-1_f32, 0_f32, 0_f32))

    south[Garnet::Scene::Components::Visibility].visible?.should be_false
    east[Garnet::Scene::Components::Visibility].visible?.should be_false
    north[Garnet::Scene::Components::Visibility].visible?.should be_true
    west[Garnet::Scene::Components::Visibility].visible?.should be_true

    # Walk upstairs to Floor 1
    player << Garnet::Scene::Components::Transform3D.new(1.0_f32, 3.5_f32, 1.0_f32)
    plugin.step(world, 0.5_f32)
    building[Garnet::Building::Components::Building].active_floor.should eq(1)
    roof_ent[Garnet::Scene::Components::Visibility].visible?.should be_false
    bcomp.floor_entities[1][Garnet::Scene::Components::Visibility].visible?.should be_true

    # Exit building -> everything restores
    player << Garnet::Scene::Components::Transform3D.new(-5.0_f32, 0.5_f32, 10.0_f32)
    plugin.step(world, 0.5_f32)
    building[Garnet::Building::Components::Building].active_floor.should be_nil
    roof_ent[Garnet::Scene::Components::Visibility].visible?.should be_true
    south[Garnet::Scene::Components::Visibility].visible?.should be_true
  end

  it "uses the active screen camera for cutaways even with an earlier camera facing the other way" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)
    draw = dummy_draw(Garnet::Color::WHITE)
    cutaway = Garnet::Building::Components::BuildingCutaway.new(
      wall_mode: Garnet::Building::CutawayMode::CompleteFade,
      fade_speed: 10_f32,
    )
    root = Garnet::Building.spawn(world, sample_l_shaped_blueprint, cutaway: cutaway) do |_tile|
      Garnet::Building::TileAsset.new([draw])
    end
    world.spawn(Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(1_f32, 0.5_f32, 1_f32))
    camera = Garnet::Scene::Components::Camera3D.perspective(0.9_f32)
    world.spawn(camera, Garnet::Scene::Components::Transform3D.new(-10_f32, 8_f32, -12_f32))
    screen = world.spawn(camera, Garnet::Scene::Components::Transform3D.new(10_f32, 8_f32, 12_f32),
      Garnet::Scene::Components::ScreenCamera3D.new)
    floor = root[Garnet::Building::Components::Building].floor_entities.first
    south = find_wall(floor, Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32))
    north = find_wall(floor, Garnet::Math::Vec3.new(0_f32, 0_f32, -1_f32))

    plugin.step(world, 0.2_f32)
    south[Garnet::Scene::Components::Visibility].visible?.should be_false
    north[Garnet::Scene::Components::Visibility].visible?.should be_true
    screen << Garnet::Scene::Components::ScreenCamera3D.new(active: false)
    plugin.step(world, 0.2_f32)
    south[Garnet::Scene::Components::Visibility].visible?.should be_true
    north[Garnet::Scene::Components::Visibility].visible?.should be_false
  ensure
    world.try &.close
  end

  it "supports Partial cutaway mode with stub swaps and scale-Y fallback, switchable at runtime" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    full_draw = dummy_draw(Garnet::Color::WHITE)
    stub_draw = dummy_draw(Garnet::Color::GRAY)

    building = Garnet::Building.spawn(
      world, sample_l_shaped_blueprint,
      cutaway: Garnet::Building::Components::BuildingCutaway.new(
        wall_mode: Garnet::Building::CutawayMode::Partial,
        stub_height: 0.45_f32,
        fade_speed: 20.0_f32,
      )
    ) do |defn|
      Garnet::Building::TileAsset.new([full_draw], defn.stub_glb ? [stub_draw] : nil)
    end

    world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(0.9_f32),
      Garnet::Scene::Components::Transform3D.new(10_f32, 8_f32, 12_f32),
    )
    world.spawn(
      Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(1.0_f32, 0.5_f32, 1.0_f32),
    )

    plugin.step(world, 0.5_f32)
    bcomp = building[Garnet::Building::Components::Building]
    roof_ent = bcomp.roof_entity || raise "Expected roof entity"
    roof_ent[Garnet::Scene::Components::Visibility].visible?.should be_false
    bcomp.floor_entities[1][Garnet::Scene::Components::Visibility].visible?.should be_false

    south = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32))
    east = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32))

    south[Garnet::Scene::Components::Visibility].visible?.should be_true
    south[Garnet::Building::Components::BuildingSegment].using_stub?.should be_true
    south_draws = [] of Garnet::Graphics::Draw3D
    south[Garnet::Scene::Components::Drawables3D].each { |draw| south_draws << draw }
    south_draws.first.color.should eq(Garnet::Color::GRAY)

    east[Garnet::Scene::Components::Visibility].visible?.should be_true
    east[Garnet::Scene::Components::Transform3D].scale.y.should be_close(0.15_f32, 1e-3_f32)

    # Switch component on building entity to CompleteFade at runtime
    building << building[Garnet::Building::Components::BuildingCutaway].with_wall_mode(Garnet::Building::CutawayMode::CompleteFade)
    plugin.step(world, 0.5_f32)
    south[Garnet::Scene::Components::Visibility].visible?.should be_false
    east[Garnet::Scene::Components::Visibility].visible?.should be_false
    east[Garnet::Scene::Components::Transform3D].scale.y.should be_close(1.0_f32, 1e-3_f32)
  end

  it "animates hinged BuildingDoor entities around their jamb pivot and respects locks" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    draw = dummy_draw
    building = Garnet::Building.spawn(world, sample_l_shaped_blueprint) { |_| Garnet::Building::TileAsset.new([draw]) }
    door_ent = building[Garnet::Building::Components::Building].door?("front_door") || raise "Expected front_door"

    Garnet::Building::Components::BuildingDoor.open!(door_ent).should be_true
    plugin.step(world, 0.1_f32)
    mid = door_ent[Garnet::Building::Components::BuildingDoor]
    mid.state.should eq(Garnet::Building::DoorState::Opening)
    mid.open_fraction.should be > 0.1_f32
    mid.open_fraction.should be < 0.9_f32

    plugin.step(world, 1.0_f32)
    opened = door_ent[Garnet::Building::Components::BuildingDoor]
    opened.state.should eq(Garnet::Building::DoorState::Open)
    opened.open_fraction.should be_close(1.0_f32, 1e-4_f32)

    Garnet::Building::Components::BuildingDoor.close!(door_ent).should be_true
    plugin.step(world, 1.0_f32)
    closed = door_ent[Garnet::Building::Components::BuildingDoor]
    closed.state.should eq(Garnet::Building::DoorState::Closed)
    closed.open_fraction.should be_close(0.0_f32, 1e-4_f32)
    door_ent << closed.with_locked(true)
    Garnet::Building::Components::BuildingDoor.open!(door_ent).should be_false
  end

  it "transforms rotated and translated buildings cleanly into local space for cutaway" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    draw = dummy_draw
    building = Garnet::Building.spawn(
      world, sample_l_shaped_blueprint,
      transform: Garnet::Scene::Components::Transform3D.new(
        position: Garnet::Math::Vec3.new(20_f32, 0_f32, 10_f32),
        rotation: Garnet::Math::Quaternion.euler(yaw: (Math::PI * 0.5).to_f32),
      ),
      cutaway: Garnet::Building::Components::BuildingCutaway.new(fade_speed: 50_f32),
    ) { |_| Garnet::Building::TileAsset.new([draw]) }

    world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(0.9_f32),
      Garnet::Scene::Components::Transform3D.new(32_f32, 8_f32, 9_f32),
    )
    world.spawn(
      Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(21_f32, 0.5_f32, 9_f32),
    )

    plugin.step(world, 0.5_f32)
    bcomp = building[Garnet::Building::Components::Building]
    roof_ent = bcomp.roof_entity || raise "Expected roof entity"
    bcomp.active_floor.should eq(0)
    roof_ent[Garnet::Scene::Components::Visibility].visible?.should be_false
  end

  it "supports partially transparent roof/upper-floor/wall layers via min_opacity without upstairs flash" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    draw = dummy_draw
    building = Garnet::Building.spawn(
      world, sample_l_shaped_blueprint,
      cutaway: Garnet::Building::Components::BuildingCutaway.new(
        wall_mode: Garnet::Building::CutawayMode::CompleteFade,
        fade_speed: 50_f32,
        min_opacity: 0.25_f32,
      ),
    ) { |_| Garnet::Building::TileAsset.new([draw]) }

    world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(0.9_f32),
      Garnet::Scene::Components::Transform3D.new(10_f32, 8_f32, 12_f32),
    )
    player = world.spawn(
      Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(1.0_f32, 0.5_f32, 1.0_f32),
    )

    plugin.step(world, 0.5_f32)
    bcomp = building[Garnet::Building::Components::Building]
    roof_ent = bcomp.roof_entity || raise "Expected roof entity"
    roof_ent[Garnet::Scene::Components::Visibility].visible?.should be_true
    roof_ent[Garnet::Building::Components::RoofLayer].current_opacity.should be_close(0.25_f32, 1e-3_f32)

    floor1 = bcomp.floor_entities[1]
    floor1[Garnet::Scene::Components::Visibility].visible?.should be_true
    floor1[Garnet::Building::Components::FloorLayer].current_opacity.should be_close(0.25_f32, 1e-3_f32)

    # Walk upstairs to floor 1: floor 1's back wall fades in to 1.0 while its front wall stays at 0.25 (zero flash!)
    player << Garnet::Scene::Components::Transform3D.new(1.0_f32, 3.6_f32, 1.0_f32)
    plugin.step(world, 0.01_f32)
    south1 = find_wall(floor1, Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32))
    south1[Garnet::Building::Components::BuildingSegment].current_opacity.should be <= 0.26_f32

    plugin.step(world, 0.5_f32)
    floor1[Garnet::Building::Components::FloorLayer].current_opacity.should be_close(1.0_f32, 1e-3_f32)
    south1[Garnet::Building::Components::BuildingSegment].current_opacity.should be_close(0.25_f32, 1e-3_f32)
  end

  it "cross-fades Partial stub walls smoothly without mutating stub_draws" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    full = dummy_draw(Garnet::Color::WHITE)
    stub = dummy_draw(Garnet::Color::GRAY)
    building = Garnet::Building.spawn(
      world, sample_l_shaped_blueprint,
      cutaway: Garnet::Building::Components::BuildingCutaway.new(
        wall_mode: Garnet::Building::CutawayMode::Partial,
        fade_speed: 4.0_f32,
      ),
    ) { |defn| Garnet::Building::TileAsset.new([full], defn.stub_glb ? [stub] : nil) }

    world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(0.9_f32),
      Garnet::Scene::Components::Transform3D.new(10_f32, 8_f32, 12_f32),
    )
    world.spawn(
      Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(1.0_f32, 0.5_f32, 1.0_f32),
    )

    # Mid-transition step: stub + fading full wall both emitted without growing stub_draws
    plugin.step(world, 0.1_f32)
    bcomp = building[Garnet::Building::Components::Building]
    south = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32))
    seg = south[Garnet::Building::Components::BuildingSegment]
    seg.current_opacity.should be_close(0.6_f32, 1e-3_f32)
    seg.stub_draws.try(&.size).should eq(1)

    # Settled step: only the 1 stub draw remains
    plugin.step(world, 0.5_f32)
    settled = [] of Garnet::Graphics::Draw3D
    south[Garnet::Scene::Components::Drawables3D].each { |draw| settled << draw }
    settled.size.should eq(1)
    settled.first.color.should eq(Garnet::Color::GRAY)
  end

  it "hides internal tiled walls when between camera and occupant and restores them when behind occupant" do
    bp = Garnet::Building::BlueprintBuilder.new("multi_room", tile_size: 2.0)
      .tile("slab", Garnet::Building::SegmentRole::FloorSlab, "pieces/slab.glb", walkable: true)
      .tile("wall_int", Garnet::Building::SegmentRole::Wall, "pieces/wall_int.glb", stub_glb: "pieces/wall_int_stub.glb")
      .floor(0, 0.0, 3.0) do |floor|
        floor.interior_box(-4.0, -3.0, 4.0, 3.0)
          .place("slab_0", "slab", Garnet::Building::SegmentRole::FloorSlab, 0.0, 0.0, 0.0)
          .place("part_0", "wall_int", Garnet::Building::SegmentRole::Wall, 0.0, 0.0, 0.0,
            facing: Garnet::Building::Facing::East, interior: true)
      end
      .build

    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    full = dummy_draw(Garnet::Color::WHITE)
    stub = dummy_draw(Garnet::Color::GRAY)
    building = Garnet::Building.spawn(
      world, bp,
      cutaway: Garnet::Building::Components::BuildingCutaway.new(
        wall_mode: Garnet::Building::CutawayMode::CompleteFade,
        fade_speed: 50_f32,
      ),
    ) { |defn| Garnet::Building::TileAsset.new([full], defn.stub_glb ? [stub] : nil) }

    world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(0.9_f32),
      Garnet::Scene::Components::Transform3D.new(10_f32, 8_f32, 10_f32),
    )
    # Start in west room (x = -2.0): internal wall at x = 0.0 lies between camera (+10) and occupant (-2)
    player = world.spawn(
      Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(-2.0_f32, 1.0_f32, 0.0_f32),
    )

    plugin.step(world, 0.5_f32)
    bcomp = building[Garnet::Building::Components::Building]
    part = find_wall(bcomp.floor_entities[0], Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32))
    part[Garnet::Building::Components::BuildingSegment].interior?.should be_true
    part[Garnet::Scene::Components::Visibility].visible?.should be_false

    # Switch to Partial mode while in west room: internal wall swaps to its cutaway stub!
    building << building[Garnet::Building::Components::BuildingCutaway].with_wall_mode(Garnet::Building::CutawayMode::Partial)
    plugin.step(world, 0.5_f32)
    part[Garnet::Scene::Components::Visibility].visible?.should be_true
    part[Garnet::Building::Components::BuildingSegment].using_stub?.should be_true

    # Cross into east room (x = +2.0): internal wall at x = 0.0 is now behind occupant -> restores to full solid!
    player << Garnet::Scene::Components::Transform3D.new(2.0_f32, 1.0_f32, 0.0_f32)
    plugin.step(world, 0.5_f32)
    part[Garnet::Building::Components::BuildingSegment].using_stub?.should be_false
    part[Garnet::Building::Components::BuildingSegment].cutaway_active?.should be_false
  end

  it "fades exterior doors out alongside their host wall in both CompleteFade and Partial modes" do
    world = Garnet::World.new
    plugin = Garnet::Building::Plugin.new
    world.add_plugin(plugin)

    full = dummy_draw(Garnet::Color::WHITE)
    stub = dummy_draw(Garnet::Color::GRAY)
    building = Garnet::Building.spawn(
      world, sample_l_shaped_blueprint,
      cutaway: Garnet::Building::Components::BuildingCutaway.new(
        wall_mode: Garnet::Building::CutawayMode::Partial,
        fade_speed: 50_f32,
      ),
    ) { |defn| Garnet::Building::TileAsset.new([full], defn.stub_glb ? [stub] : nil) }

    world.spawn(
      Garnet::Scene::Components::Camera3D.perspective(0.9_f32),
      Garnet::Scene::Components::Transform3D.new(10_f32, 8_f32, 12_f32),
    )
    player = world.spawn(
      Garnet::Building::Components::CutawayTarget.new,
      Garnet::Scene::Components::Transform3D.new(1.0_f32, 0.5_f32, 1.0_f32),
    )

    # Inside floor 0 in Partial mode: front wall swaps to stub AND front door fades completely out
    plugin.step(world, 0.5_f32)
    door_ent = building[Garnet::Building::Components::Building].door?("front_door") || raise "Expected front_door"
    door_ent[Garnet::Scene::Components::Visibility].visible?.should be_false
    door_ent[Garnet::Building::Components::BuildingSegment].current_opacity.should be_close(0.0_f32, 1e-3_f32)

    # Switch to CompleteFade with min_opacity 0.20: door settles cleanly at min_opacity
    building << building[Garnet::Building::Components::BuildingCutaway]
      .with_wall_mode(Garnet::Building::CutawayMode::CompleteFade)
      .with_min_opacity(0.20_f32)
    plugin.step(world, 0.5_f32)
    door_ent[Garnet::Scene::Components::Visibility].visible?.should be_true
    door_ent[Garnet::Building::Components::BuildingSegment].current_opacity.should be_close(0.20_f32, 1e-3_f32)

    # Step outside: door restores to full opacity
    player << Garnet::Scene::Components::Transform3D.new(1.0_f32, 0.5_f32, 8.0_f32)
    plugin.step(world, 0.5_f32)
    door_ent[Garnet::Scene::Components::Visibility].visible?.should be_true
    door_ent[Garnet::Building::Components::BuildingSegment].current_opacity.should be_close(1.0_f32, 1e-3_f32)
  end

  it "round-trips open_spans on wall TilePlacement entries" do
    builder = Garnet::Building::BlueprintBuilder.new("boathouse_open", tile_size: 2.4_f32)
    builder.tile("wall_open", Garnet::Building::SegmentRole::Wall, "pieces/wall.glb")
    builder.floor(0, 0.0_f32, 3.0_f32) do |floor|
      floor.place("f0_wall_right", "wall_open", Garnet::Building::SegmentRole::Wall,
        4.8_f32, 0_f32, 0_f32,
        facing: Garnet::Building::Facing::East,
        open_spans: [[-2.4_f32, 4.8_f32]])
    end

    bp = builder.build
    roundtrip = Garnet::Building::Blueprint.from_json(bp.to_json)
    wall = roundtrip.floors.first.tiles.first
    wall.open_spans.should eq([[-2.4_f32, 4.8_f32]])
  end
end
