module Garnet::Building
  # Complete compiled output of `BuildingSolver.build`: batched splat-ready 3D
  # structural meshes + exact socket-snapped micro-prop placements + 2D footprints.
  class BuiltBuilding
    getter wall_mesh : Garnet::Graphics::Mesh3D?
    getter roof_mesh : Garnet::Graphics::Mesh3D?
    getter floor_mesh : Garnet::Graphics::Mesh3D?
    getter props : Array(PropInstance)
    getter sockets : Array(PropSocket)
    getter footprint_loops : Array(BoundaryLoop)
    getter bounds : Garnet::Math::Bounds3D

    def initialize(
      @wall_mesh : Garnet::Graphics::Mesh3D?,
      @roof_mesh : Garnet::Graphics::Mesh3D?,
      @floor_mesh : Garnet::Graphics::Mesh3D?,
      @props : Array(PropInstance),
      @sockets : Array(PropSocket),
      @footprint_loops : Array(BoundaryLoop),
      @bounds : Garnet::Math::Bounds3D,
    )
    end
  end

  # Top-level deterministic dynamic building solver.
  #
  # Transforms a `BuildingDocument` + `BuildingTheme` (plus optional terrain height
  # sampler & water plane) into a `BuiltBuilding` composed of batched architectural
  # splat meshes (`wall_mesh`, `roof_mesh`, `floor_mesh`) and deterministic
  # `PropInstance` placements for ultra-HD micro-props.
  module BuildingSolver
    def self.build(
      doc : BuildingDocument,
      theme : BuildingTheme,
      *,
      height_sampler : Proc(Float32, Float32, Float32)? = nil,
      water_y : Float32? = nil,
    ) : BuiltBuilding
      rng = DeterministicRng.new(doc.seed)
      wall_builder = MeshBuilder.new(organic_warp: theme.organic_warp, seed: doc.seed)
      roof_builder = MeshBuilder.new(organic_warp: theme.organic_warp * 0.8_f32, seed: doc.seed ^ 0x51a7_u64)
      floor_builder = MeshBuilder.new(organic_warp: theme.organic_warp * 0.35_f32, seed: doc.seed ^ 0x9c21_u64)

      sockets = [] of PropSocket
      footprint_loops = [] of BoundaryLoop

      default_wall_splat = SplatWeights.from_array(doc.wall_splat)
      default_roof_splat = SplatWeights.from_array(doc.roof_splat)
      default_floor_splat = SplatWeights.from_array(doc.floor_splat)

      current_y = doc.base_elevation
      story_count = doc.stories.size

      doc.stories.each_with_index do |story_spec, story_idx|
        story_h = story_spec.height || theme.story_height
        grid = WangGrid.from_story(
          story_spec, story_idx, theme.cell_size,
          default_wall_splat, default_roof_splat, default_floor_splat
        )

        # 1. Extract walkable deck loops (all occupied cells: Interior + Porch + Tower)
        deck_loops = grid.extract_loops(EdgeKind::PorchEdge, &.occupied?)
        # 2. Extract enclosed main building loops (Interior cells)
        interior_loops = grid.extract_loops(EdgeKind::ExteriorWall, &.kind.interior?)
        # 3. Extract separate tower loops (Tower cells, e.g., conical round watchtower / bay)
        tower_loops = grid.extract_loops(EdgeKind::TowerWall, &.tower?)

        all_enclosed = interior_loops + tower_loops
        footprint_loops.concat(deck_loops) if story_idx == 0

        # 4. Build floor deck, porch columns/railings/awnings/brows, and ground foundations/stilts/boulders
        RoofStairBuilder.build_deck_and_foundation(
          deck_loops, all_enclosed, current_y, story_h, story_idx,
          theme, doc, floor_builder, roof_builder, sockets, height_sampler, water_y
        )

        # 5. Build walls, planar-subdivided extruded openings, jambs, sills, headers, timber framing
        all_enclosed.each do |loop|
          WallBuilder.build_loop(
            loop, current_y, story_h, theme, doc,
            wall_builder, floor_builder, sockets, rng
          )
        end

        # 6. Build roof over top story, or a sweeping veranda skirt roof over wider lower stories
        is_top_story = (story_idx == story_count - 1)
        roof_targets = deck_loops.empty? ? interior_loops : deck_loops
        if is_top_story
          roof_targets.each do |r_loop|
            RoofStairBuilder.build_roof(
              r_loop, current_y + story_h, story_idx, theme, doc,
              roof_builder, wall_builder, floor_builder, sockets,
              style_override: story_spec.roof_style
            )
          end
        else
          roof_targets.each do |r_loop|
            RoofStairBuilder.build_skirt_roof(r_loop, current_y + story_h, theme, doc, roof_builder, floor_builder)
          end
        end

        # Dedicated tower loops always receive a conical crown on the top story
        if is_top_story && !tower_loops.empty?
          tower_loops.each do |t_loop|
            RoofStairBuilder.build_roof(
              t_loop, current_y + story_h + 0.45_f32, story_idx, theme, doc,
              roof_builder, wall_builder, floor_builder, sockets,
              style_override: RoofStyle::Conical
            )
          end
        end

        current_y += story_h
      end

      # 7. Build staircases connecting decks to terrain/docks
      RoofStairBuilder.build_stairs(doc, theme, floor_builder, sockets, height_sampler)

      # 8. Resolve sockets deterministically against theme's prop catalog & doc overrides
      props = resolve_props(sockets, theme, doc, rng)

      wall_mesh = wall_builder.to_mesh3d?
      roof_mesh = roof_builder.to_mesh3d?
      floor_mesh = floor_builder.to_mesh3d?
      bounds = compute_combined_bounds(wall_mesh, roof_mesh, floor_mesh)

      BuiltBuilding.new(wall_mesh, roof_mesh, floor_mesh, props, sockets, footprint_loops, bounds)
    end

    private def self.resolve_props(
      sockets : Array(PropSocket),
      theme : BuildingTheme,
      doc : BuildingDocument,
      rng : DeterministicRng,
    ) : Array(PropInstance)
      instances = [] of PropInstance
      sockets.each do |socket|
        rule = pick_rule_for_socket(socket, theme, doc, rng)
        next unless rule
        instances << instantiate_prop(socket, rule, rng)
      end
      instances
    end

    private def self.pick_rule_for_socket(
      socket : PropSocket,
      theme : BuildingTheme,
      doc : BuildingDocument,
      rng : DeterministicRng,
    ) : PropRule?
      override_asset = doc.prop_overrides[socket.id]? || socket.preferred_asset
      rules = theme.props[socket.tag]?
      if override_asset
        return nil if override_asset.empty?
        matched = rules.try &.find { |entry| entry.asset == override_asset }
        return matched || PropRule.new(override_asset)
      end
      return nil if rules.nil? || rules.empty?
      pick_weighted_rule(rules, rng)
    end

    private def self.instantiate_prop(
      socket : PropSocket,
      rule : PropRule,
      rng : DeterministicRng,
    ) : PropInstance
      sx = rule.scale
      sy = rule.scale
      sz = rule.scale
      if rule.fit_width? && rule.nominal_width > 1e-4_f32
        sx *= (socket.width / rule.nominal_width).clamp(0.45_f32, 2.5_f32)
      end
      if rule.fit_height? && rule.nominal_height > 1e-4_f32
        sy *= (socket.height / rule.nominal_height).clamp(0.45_f32, 2.5_f32)
      end
      if rule.scale_jitter > 0_f32
        jitter = 1_f32 + rng.range(-rule.scale_jitter, rule.scale_jitter)
        sx *= jitter
        sy *= jitter
        sz *= jitter
      end

      ox = rule.offset[0]? || 0_f32
      oy = rule.offset[1]? || 0_f32
      oz = rule.offset[2]? || 0_f32
      pos = socket.position +
            socket.tangent * ox +
            Garnet::Math::Vec3.new(0_f32, oy, 0_f32) +
            socket.normal * oz
      yaw = socket.yaw + (rule.rotation_offset_deg.to_f64 * ::Math::PI / 180.0).to_f32

      PropInstance.new(
        asset: rule.asset,
        position: pos,
        rotation_y: yaw,
        scale: Garnet::Math::Vec3.new(sx, sy, sz),
        socket_id: socket.id,
        tag: socket.tag,
        cull_distance: rule.cull_distance
      )
    end

    private def self.pick_weighted_rule(rules : Array(PropRule), rng : DeterministicRng) : PropRule
      return rules.first if rules.size == 1
      total = 0_f32
      rules.each { |entry| total += ::Math.max(0_f32, entry.weight) }
      return rules.first if total <= 1e-6_f32
      pick = rng.next_float * total
      acc = 0_f32
      rules.each do |entry|
        acc += ::Math.max(0_f32, entry.weight)
        return entry if pick <= acc
      end
      rules.last
    end

    private def self.compute_combined_bounds(
      wall_mesh : Garnet::Graphics::Mesh3D?,
      roof_mesh : Garnet::Graphics::Mesh3D?,
      floor_mesh : Garnet::Graphics::Mesh3D?,
    ) : Garnet::Math::Bounds3D
      min_x = Float32::INFINITY
      min_y = Float32::INFINITY
      min_z = Float32::INFINITY
      max_x = -Float32::INFINITY
      max_y = -Float32::INFINITY
      max_z = -Float32::INFINITY
      found = false

      {wall_mesh, roof_mesh, floor_mesh}.each do |mesh|
        next unless mesh
        found = true
        b = mesh.bounds
        min_x = b.minimum.x if b.minimum.x < min_x
        min_y = b.minimum.y if b.minimum.y < min_y
        min_z = b.minimum.z if b.minimum.z < min_z
        max_x = b.maximum.x if b.maximum.x > max_x
        max_y = b.maximum.y if b.maximum.y > max_y
        max_z = b.maximum.z if b.maximum.z > max_z
      end

      return Garnet::Math::Bounds3D.new(Garnet::Math::Vec3.new, Garnet::Math::Vec3.new) unless found
      Garnet::Math::Bounds3D.new(
        Garnet::Math::Vec3.new(min_x, min_y, min_z),
        Garnet::Math::Vec3.new(max_x, max_y, max_z)
      )
    end
  end
end
