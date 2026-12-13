require "garnet-ecs"
require "garnet-math"
require "garnet-graphics"
require "garnet-scene"
require "./blueprint"
require "./components"

module Garnet::Building
  # Mesh drawables resolved for one tile definition: full geometry + optional low cutaway stub.
  struct TileAsset
    getter full : Array(Garnet::Graphics::Draw3D)
    getter stub : Array(Garnet::Graphics::Draw3D)?

    def initialize(@full : Array(Garnet::Graphics::Draw3D),
                   @stub : Array(Garnet::Graphics::Draw3D)? = nil)
    end
  end

  # Spawns a layered, cutaway-capable building entity hierarchy from *blueprint*.
  #
  # The yielded block resolves each `TileDefinition` into its `TileAsset` (full draws plus
  # optional partial-cutaway stub draws), keeping `garnet-building` decoupled from any
  # specific asset loader while integrating cleanly with `garnet-model-gltf` or procedural meshes.
  def self.spawn(world : Garnet::World, blueprint : Blueprint, *,
                 transform : Garnet::Scene::Components::Transform3D = Garnet::Scene::Components::Transform3D.new,
                 cutaway : Components::BuildingCutaway = Components::BuildingCutaway.new,
                 parent : Garnet::Entity? = nil,
                 defer_interior_props : Bool = false,
                 &loader : TileDefinition -> TileAsset) : Garnet::Entity
    cache = {} of String => TileAsset
    resolve = ->(tile_id : String) do
      cache.fetch(tile_id) do
        defn = blueprint.palette[tile_id]? || raise ArgumentError.new("Unknown tile '#{tile_id}' in blueprint '#{blueprint.id}'")
        cache[tile_id] = loader.call(defn)
      end
    end

    root = world.spawn(
      transform,
      Garnet::Scene::Components::Visibility.new(true),
      cutaway,
      parent: parent,
    )

    floor_entities = [] of Garnet::Entity
    door_entities = {} of String => Garnet::Entity

    blueprint.floors.each do |floor|
      floor_ent = world.spawn(
        Garnet::Scene::Components::Transform3D.new(0_f32, floor.elevation_y, 0_f32),
        Garnet::Scene::Components::Visibility.new(true),
        Components::FloorLayer.new(root, floor.index, floor.elevation_y, floor.height),
        parent: root,
      )
      floor_entities << floor_ent

      floor.tiles.each do |placement|
        next if defer_interior_props && placement.furniture?
        asset = resolve.call(placement.tile_id)
        piece = spawn_floor_tile(world, root, floor_ent, floor, placement, asset)
        if door = placement.door
          door_entities[door.id] = piece
        end
      end
    end

    roof_entity : Garnet::Entity? = nil
    if roof = blueprint.roof
      roof_ent = world.spawn(
        Garnet::Scene::Components::Transform3D.new(0_f32, roof.elevation_y, 0_f32),
        Garnet::Scene::Components::Visibility.new(true),
        Components::RoofLayer.new(root),
        parent: root,
      )
      roof_entity = roof_ent

      roof.tiles.each do |placement|
        asset = resolve.call(placement.tile_id)
        yaw_rad = (placement.yaw_deg * ::Math::PI / 180.0).to_f32
        local_y = placement.position[1] - roof.elevation_y
        pos = Garnet::Math::Vec3.new(placement.position[0], local_y, placement.position[2])
        scl = placement.local_scale
        rot = Garnet::Math::Quaternion.euler(yaw: yaw_rad)

        world.spawn(
          Garnet::Scene::Components::Transform3D.new(position: pos, rotation: rot, scale: scl),
          Garnet::Scene::Components::Visibility.new(true),
          Garnet::Scene::Components::Drawables3D.new(asset.full),
          Components::BuildingSegment.new(
            root, -1, SegmentRole::Roof, asset.full, asset.stub,
            base_scale: scl,
          ),
          parent: roof_ent,
        )
      end
    end

    root << Components::Building.new(blueprint, floor_entities, roof_entity, door_entities, furnished: !defer_interior_props)
    root
  end

  # Mount the interior props of a deferred building under their original
  # floor layers. Resolve everything first so a failed load can be retried.
  def self.furnish(world : Garnet::World, root : Garnet::Entity, &loader : TileDefinition -> TileAsset) : Nil
    building = root[Components::Building]
    return if building.furnished?
    blueprint = building.blueprint
    cache = {} of String => TileAsset
    blueprint.floors.each do |floor|
      floor.tiles.each do |placement|
        next unless placement.furniture?
        id = placement.tile_id
        cache[id] ||= loader.call(blueprint.palette[id])
      end
    end
    blueprint.floors.each_with_index do |floor, index|
      floor.tiles.each do |placement|
        next unless placement.furniture?
        spawn_floor_tile(world, root, building.floor_entities[index], floor, placement, cache[placement.tile_id])
      end
    end
    root << building.with_furniture(true)
  end

  # Keep the same shell, hinge states, colliders and active floor.
  def self.unfurnish(world : Garnet::World, root : Garnet::Entity) : Nil
    building = root[Components::Building]
    return unless building.furnished?
    building.floor_entities.each do |layer|
      layer.children.to_a.each do |child|
        segment = child[Components::BuildingSegment]?
        world.destroy(child) if segment && segment.role.prop? && segment.interior?
      end
    end
    root << building.with_furniture(false)
  end

  private def self.spawn_floor_tile(world, root, layer, floor, placement, asset) : Garnet::Entity
    yaw = (placement.yaw_deg * ::Math::PI / 180.0).to_f32
    local_y = placement.position[1] - floor.elevation_y
    pos = Garnet::Math::Vec3.new(placement.position[0], local_y, placement.position[2])
    scale = placement.local_scale
    rot = Garnet::Math::Quaternion.euler(yaw: yaw)
    role = placement.door ? SegmentRole::DoorLeaf : placement.role
    piece = world.spawn(
      Garnet::Scene::Components::Transform3D.new(position: pos, rotation: rot, scale: scale),
      Garnet::Scene::Components::Visibility.new(true),
      Garnet::Scene::Components::Drawables3D.new(asset.full),
      Components::BuildingSegment.new(
        root, floor.index, role, asset.full, asset.stub,
        outward_normal: placement.local_normal, room_id: placement.room_id,
        wall_height: placement.wall_height || floor.height,
        base_scale: scale, interior: placement.interior?,
      ),
      parent: layer,
    )
    if door = placement.door
      sign = door.swing_inward? ? 1_f32 : -1_f32
      angle = (door.open_angle_deg * ::Math::PI / 180.0).to_f32 * sign
      piece << Components::BuildingDoor.new(root, door.id, floor.index,
        closed_yaw: yaw, open_angle_rad: angle, locked: door.locked?)
    end
    piece
  end
end
