require "garnet-ecs"
require "garnet-math"
require "garnet-graphics"
require "garnet-scene"
require "./blueprint"
require "./components"

module Garnet::Building
  # ECS plugin driving layered building cutaway visibility and hinged door animations.
  #
  # Install once on a `Garnet::World`:
  # ```
  # world.add_plugin(Garnet::Building::Plugin.new)
  # ```
  class Plugin
    include Garnet::Plugin

    alias S = Garnet::Scene::Components
    alias G = Garnet::Graphics
    alias V3 = Garnet::Math::Vec3

    def initialize(*, @phase : Garnet::Schedule::Phase = :post_update, @order : Int32 = -10)
    end

    def build(world : Garnet::World) : Nil
      world.schedule.add(@phase, @order, name: "building.doors") do |ecs_world, delta|
        update_doors(ecs_world, delta)
      end
      world.schedule.add(@phase, @order + 1, name: "building.cutaway") do |ecs_world, delta|
        update_cutaway(ecs_world, delta)
      end
    end

    # Runs both door animation and cutaway visibility in one step.
    def step(world : Garnet::World, seconds : Float32) : Nil
      update_doors(world, seconds)
      update_cutaway(world, seconds)
    end

    def update_doors(world : Garnet::World, seconds : Float32) : Nil
      delta = {seconds, 0_f32}.max
      world.query(Components::BuildingDoor, S::Transform3D) do |entity, door, xform|
        diff = door.target_angle - door.current_angle
        next if diff.abs < 1e-5_f32 && (door.state.open? || door.state.closed?)

        max_step = door.speed_rad_per_sec * delta
        next_angle = if diff.abs <= max_step
                       door.target_angle
                     else
                       door.current_angle + (diff > 0_f32 ? max_step : -max_step)
                     end
        next_state = resolve_door_state(next_angle, door.target_angle, diff)

        entity << door.with_motion(next_angle, door.target_angle, next_state)
        entity << S::Transform3D.new(
          position: xform.position,
          rotation: Garnet::Math::Quaternion.euler(yaw: door.closed_yaw + next_angle),
          scale: xform.scale,
        )
      end
    end

    def update_cutaway(world : Garnet::World, seconds : Float32) : Nil
      delta = {seconds, 0_f32}.max
      targets = collect_targets(world)
      cam_world_pos = active_camera_position(world)

      world.query(Components::Building, Components::BuildingCutaway) do |building_ent, building, cutaway|
        update_building_cutaway(building_ent, building, cutaway, targets, cam_world_pos, delta)
      end
    end

    private def resolve_door_state(next_angle : Float32, target_angle : Float32, diff : Float32) : DoorState
      if (next_angle - target_angle).abs < 1e-4_f32
        target_angle.abs < 1e-4_f32 ? DoorState::Closed : DoorState::Open
      else
        diff > 0_f32 ? DoorState::Opening : DoorState::Closing
      end
    end

    private def collect_targets(world : Garnet::World) : Array(V3)
      targets = [] of V3
      world.query(Components::CutawayTarget) do |entity, _|
        targets << world_position_3d(entity)
      end
      targets
    end

    private def active_camera_position(world : Garnet::World) : V3?
      fallback : V3? = nil
      world.query(S::Camera3D) do |cam_ent, _|
        pos = world_position_3d(cam_ent)
        if screen_cam = cam_ent[S::ScreenCamera3D]?
          return pos if screen_cam.active?
        elsif fallback.nil?
          fallback = pos
        end
      end
      fallback
    end

    private def update_building_cutaway(building_ent : Garnet::Entity, building : Components::Building,
                                        cutaway : Components::BuildingCutaway, targets : Array(V3),
                                        cam_world_pos : V3?, delta : Float32) : Nil
      b_inv = world_transform_3d(building_ent).inverse_affine_3d? || Garnet::Math::Mat4.identity
      occ_floor, occ_local = detect_occupant(building.blueprint, b_inv, targets, cutaway.enabled?)
      building_ent << building.with_active_floor(occ_floor) if building.active_floor != occ_floor

      cam_local = cam_world_pos.try do |cam_world|
        cx, cy, cz, _ = b_inv.transform(cam_world.x, cam_world.y, cam_world.z)
        V3.new(cx, cy, cz)
      end

      if roof_ent = building.roof_entity
        update_roof_layer(roof_ent, cutaway, occ_floor, delta)
      end

      building.floor_entities.each do |floor_ent|
        update_floor_layer(floor_ent, building.blueprint, cutaway, occ_floor, occ_local, cam_local, delta)
      end
    end

    private def detect_occupant(blueprint : Blueprint, b_inv : Garnet::Math::Mat4,
                                targets : Array(V3), enabled : Bool) : Tuple(Int32?, V3?)
      return {nil, nil} unless enabled
      targets.each do |t_world|
        tx, ty, tz, _ = b_inv.transform(t_world.x, t_world.y, t_world.z)
        local_p = V3.new(tx, ty, tz)
        if floor = blueprint.floor_at(local_p)
          return {floor.index, local_p}
        end
      end
      {nil, nil}
    end

    private def update_roof_layer(roof_ent : Garnet::Entity, cutaway : Components::BuildingCutaway,
                                  occ_floor : Int32?, delta : Float32) : Nil
      roof_layer = roof_ent[Components::RoofLayer]?
      return unless roof_layer
      hide_roof = cutaway.enabled? && cutaway.hide_floors_above? && !occ_floor.nil?
      target_op = hide_roof ? cutaway.min_opacity : 1_f32
      next_op = step_opacity(roof_layer.current_opacity, target_op, cutaway.fade_speed, delta)
      roof_ent << roof_layer.with_opacity(next_op, target_op)
      apply_layer_opacity(roof_ent, next_op)
    end

    private def update_floor_layer(floor_ent : Garnet::Entity, blueprint : Blueprint,
                                   cutaway : Components::BuildingCutaway,
                                   occ_floor : Int32?, occ_local : V3?, cam_local : V3?,
                                   delta : Float32) : Nil
      floor_layer = floor_ent[Components::FloorLayer]?
      return unless floor_layer

      hide_floor = floor_hidden_above?(floor_layer.floor_index, occ_floor, cutaway)
      prev_op = floor_layer.current_opacity
      target_op = hide_floor ? cutaway.min_opacity : 1_f32
      next_op = step_opacity(prev_op, target_op, cutaway.fade_speed, delta)
      floor_ent << floor_layer.with_opacity(next_op, target_op)

      if next_op <= 0.01_f32
        floor_ent << S::Visibility.new(false)
        return
      end

      floor_ent << S::Visibility.new(true)
      is_active = cutaway.enabled? && cutaway.hide_occluding_walls? && occ_floor == floor_layer.floor_index
      center = floor_center(blueprint, floor_layer.floor_index)
      update_floor_segments(floor_ent, is_active, prev_op, next_op, center, occ_local, cam_local, cutaway, delta)
    end

    private def floor_center(blueprint : Blueprint, floor_index : Int32) : V3
      floor = blueprint.floors.find { |plan| plan.index == floor_index }
      return V3.new unless floor
      boxes = floor.interior_boxes
      unless boxes.empty?
        cx = boxes.sum { |box| (box.min[0] + box.max[0]) * 0.5_f32 } / boxes.size
        cy = boxes.sum { |box| (box.min[1] + box.max[1]) * 0.5_f32 } / boxes.size
        cz = boxes.sum { |box| (box.min[2] + box.max[2]) * 0.5_f32 } / boxes.size
        return V3.new(cx, cy, cz)
      end
      cells = floor.cells
      return V3.new if cells.empty?
      cs = floor.cell_size
      cx = cells.sum { |cell| floor.origin_x + (cell.gx + 0.5_f32) * cs } / cells.size
      cz = cells.sum { |cell| floor.origin_z + (cell.gy + 0.5_f32) * cs } / cells.size
      V3.new(cx, floor.elevation_y, cz)
    end

    private def floor_hidden_above?(floor_index : Int32, occ_floor : Int32?,
                                    cutaway : Components::BuildingCutaway) : Bool
      return false unless cutaway.enabled? && cutaway.hide_floors_above?
      active_idx = occ_floor
      !active_idx.nil? && floor_index > active_idx
    end

    private def update_floor_segments(floor_ent : Garnet::Entity, is_active_floor : Bool,
                                      prev_layer_op : Float32, layer_op : Float32,
                                      center : V3, occ_local : V3?, cam_local : V3?,
                                      cutaway : Components::BuildingCutaway, delta : Float32) : Nil
      floor_ent.children.each do |seg_ent|
        seg = seg_ent[Components::BuildingSegment]?
        next unless seg

        eligible = seg.role.wall_cutaway_eligible? || seg.role.door_leaf?
        occluding = is_active_floor &&
                    eligible &&
                    wall_occludes?(seg_ent, seg, center, occ_local, cam_local, cutaway.camera_normal_threshold)

        apply_segment_cutaway(seg_ent, seg, occluding, prev_layer_op, layer_op, cutaway, delta)
      end
    end

    private def wall_occludes?(seg_ent : Garnet::Entity, seg : Components::BuildingSegment,
                               center : V3, occ_local : V3?, cam_local : V3?,
                               normal_threshold : Float32) : Bool
      return false unless cam_local
      normal = seg.outward_normal
      return false unless normal

      to_cam_x = cam_local.x - center.x
      to_cam_z = cam_local.z - center.z
      len = ::Math.sqrt(to_cam_x * to_cam_x + to_cam_z * to_cam_z).to_f32
      return false if len < 1e-4_f32
      dir_x = to_cam_x / len
      dir_z = to_cam_z / len

      if seg.interior?
        return false unless occ_local
        facing_abs = (normal.x * dir_x + normal.z * dir_z).abs
        return false unless facing_abs >= normal_threshold
        seg_pos = seg_ent[S::Transform3D]?.try(&.position) || V3.new
        d_cam = (cam_local.x - seg_pos.x) * normal.x + (cam_local.z - seg_pos.z) * normal.z
        d_occ = (occ_local.x - seg_pos.x) * normal.x + (occ_local.z - seg_pos.z) * normal.z
        cam_sign = d_cam >= 0_f32 ? 1_f32 : -1_f32
        return (d_occ * cam_sign) <= 0.35_f32
      end

      facing_dot = normal.x * dir_x + normal.z * dir_z
      facing_dot >= normal_threshold
    end

    private def apply_segment_cutaway(seg_ent : Garnet::Entity, seg : Components::BuildingSegment,
                                      occluding : Bool, prev_layer_op : Float32, layer_op : Float32,
                                      cutaway : Components::BuildingCutaway, delta : Float32) : Nil
      if seg.role.door_leaf?
        apply_complete_fade(seg_ent, seg, occluding, prev_layer_op, layer_op, cutaway, delta)
        return
      end
      case cutaway.wall_mode
      in CutawayMode::CompleteFade
        apply_complete_fade(seg_ent, seg, occluding, prev_layer_op, layer_op, cutaway, delta)
      in CutawayMode::Partial
        apply_partial_cutaway(seg_ent, seg, occluding, prev_layer_op, layer_op, cutaway, delta)
      end
    end

    private def apply_complete_fade(seg_ent : Garnet::Entity, seg : Components::BuildingSegment,
                                    occluding : Bool, prev_layer_op : Float32, layer_op : Float32,
                                    cutaway : Components::BuildingCutaway, delta : Float32) : Nil
      restore_segment_scale(seg_ent, seg.base_scale) if seg.using_stub?
      start_op = (occluding && !seg.cutaway_active? && prev_layer_op < 0.99_f32) ? {seg.current_opacity, prev_layer_op}.min : seg.current_opacity
      target_op = occluding ? cutaway.min_opacity : 1_f32
      next_op = step_opacity(start_op, target_op, cutaway.fade_speed, delta)
      seg_ent << seg.with_state(current_opacity: next_op, target_opacity: target_op,
        cutaway_active: occluding, using_stub: false)

      eff_op = (next_op * layer_op).clamp(0_f32, 1_f32)
      if eff_op <= 0.01_f32
        seg_ent << S::Visibility.new(false)
      else
        seg_ent << S::Visibility.new(true)
        seg_ent << S::Drawables3D.new(modulated_draws(seg.full_draws, eff_op))
      end
    end

    private def apply_partial_cutaway(seg_ent : Garnet::Entity, seg : Components::BuildingSegment,
                                      occluding : Bool, prev_layer_op : Float32, layer_op : Float32,
                                      cutaway : Components::BuildingCutaway, delta : Float32) : Nil
      seg_ent << S::Visibility.new(true)

      if stub = seg.stub_draws
        restore_segment_scale(seg_ent, seg.base_scale)
        start_op = (occluding && !seg.cutaway_active? && prev_layer_op < 0.99_f32) ? 0_f32 : seg.current_opacity
        target_op = occluding ? 0_f32 : 1_f32
        next_op = step_opacity(start_op, target_op, cutaway.fade_speed, delta)
        seg_ent << seg.with_state(current_opacity: next_op, target_opacity: target_op,
          cutaway_active: occluding, using_stub: occluding || next_op < 0.99_f32)

        if next_op <= 0.01_f32
          seg_ent << S::Drawables3D.new(modulated_draws(stub, layer_op))
        elsif next_op >= 0.999_f32
          seg_ent << S::Drawables3D.new(modulated_draws(seg.full_draws, layer_op))
        else
          # Smooth synchronized cross-fade: solid stub wall underneath while upper wall dissolves in lockstep
          blended = modulated_draws(stub, layer_op).dup
          blended.concat(modulated_draws(seg.full_draws, (next_op * layer_op).clamp(0_f32, 1_f32)))
          seg_ent << S::Drawables3D.new(blended)
        end
      elsif occluding
        seg_ent << seg.with_state(current_opacity: 1_f32, target_opacity: 1_f32,
          cutaway_active: true, using_stub: true)
        target_sy = (cutaway.stub_height / {seg.wall_height, 0.25_f32}.max).clamp(0.08_f32, 1_f32) * seg.base_scale.y
        lerp_segment_scale_y(seg_ent, target_sy, seg.base_scale, cutaway.fade_speed, delta)
        seg_ent << S::Drawables3D.new(modulated_draws(seg.full_draws, layer_op))
      else
        seg_ent << seg.with_state(current_opacity: 1_f32, target_opacity: 1_f32,
          cutaway_active: false, using_stub: false)
        lerp_segment_scale_y(seg_ent, seg.base_scale.y, seg.base_scale, cutaway.fade_speed, delta)
        seg_ent << S::Drawables3D.new(modulated_draws(seg.full_draws, layer_op))
      end
    end

    private def apply_layer_opacity(layer_ent : Garnet::Entity, opacity : Float32) : Nil
      if opacity <= 0.01_f32
        layer_ent << S::Visibility.new(false)
        return
      end
      layer_ent << S::Visibility.new(true)
      layer_ent.children.each do |seg_ent|
        seg = seg_ent[Components::BuildingSegment]?
        next unless seg
        seg_ent << S::Visibility.new(true)
        seg_ent << S::Drawables3D.new(modulated_draws(seg.full_draws, opacity))
      end
    end

    private def modulated_draws(draws : Array(G::Draw3D), opacity : Float32) : Array(G::Draw3D)
      return draws if opacity >= 0.999_f32
      draws.map do |draw|
        mat = draw.material
        tinted = Garnet::Color.new(mat.tint.red, mat.tint.green, mat.tint.blue, mat.tint.alpha * opacity)
        faded = G::Material3D.new(
          tinted, mat.texture, mat.sampler,
          G::Alpha3D::Blend, mat.cutoff, mat.unlit?, mat.double_sided?,
          region: mat.region, program: mat.program, parameters: mat.parameters,
          casts_shadow: false, physical: mat.physical,
          outline_pixels: mat.outline_pixels, outline_distance: mat.outline_distance,
          soft_depth: mat.soft_depth, reads_scene_depth: mat.reads_scene_depth?,
          depth_write: mat.alpha.opaque?, receives_planar_reflection: mat.receives_planar_reflection?,
          uv_set: mat.uv_set, lightmap: mat.lightmap, vertex: mat.vertex,
        )
        G::Draw3D.new(draw.mesh, draw.transform, material: faded, surface: draw.surface,
          skin: draw.skin, highlighted: draw.highlighted?,
          previous_transform: draw.previous_transform, morph_weights: draw.morph_weights)
      end
    end

    private def step_opacity(current : Float32, target : Float32, speed : Float32, delta : Float32) : Float32
      return target if speed <= 0_f32 || delta <= 0_f32
      diff = target - current
      step = speed * delta
      diff.abs <= step ? target : current + (diff > 0_f32 ? step : -step)
    end

    private def restore_segment_scale(entity : Garnet::Entity, base_scale : V3) : Nil
      if xform = entity[S::Transform3D]?
        return if xform.scale == base_scale
        entity << S::Transform3D.new(position: xform.position, rotation: xform.rotation, scale: base_scale)
      end
    end

    private def lerp_segment_scale_y(entity : Garnet::Entity, target_sy : Float32, base_scale : V3,
                                     speed : Float32, delta : Float32) : Nil
      if xform = entity[S::Transform3D]?
        next_sy = step_opacity(xform.scale.y, target_sy, speed, delta)
        return if (next_sy - xform.scale.y).abs < 1e-5_f32
        entity << S::Transform3D.new(
          position: xform.position,
          rotation: xform.rotation,
          scale: V3.new(base_scale.x, next_sy, base_scale.z),
        )
      end
    end

    private def world_transform_3d(entity : Garnet::Entity) : Garnet::Math::Mat4
      chain = [] of Garnet::Entity
      cur : Garnet::Entity? = entity
      while node = cur
        chain << node
        cur = node.parent
      end
      mat = Garnet::Math::Mat4.identity
      chain.reverse_each do |ancestor|
        mat = mat * Garnet::Scene.local_frame_3d(ancestor)
      end
      mat
    end

    private def world_position_3d(entity : Garnet::Entity) : V3
      mat = world_transform_3d(entity)
      V3.new(mat[0, 3], mat[1, 3], mat[2, 3])
    end
  end
end
