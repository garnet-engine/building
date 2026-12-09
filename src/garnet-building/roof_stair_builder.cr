module Garnet::Building
  # Procedural roofs (flared Pacific catenary gable, hip, tiered gable, conical,
  # flat parapet), porch decks & railings, terrain-conforming foundations /
  # X-braced over-water timber stilts, and staircases.
  module RoofStairBuilder
    private record GableContext,
      cx : Float32,
      cz : Float32,
      span_x : Float32,
      span_z : Float32,
      ridge_along_x : Bool,
      half_ridge : Float32,
      half_slope : Float32,
      y_eave : Float32,
      ridge_h : Float32,
      flare : Float32,
      roof_thick : Float32,
      roof_splat : SplatWeights,
      mid_splat : SplatWeights,
      eave_splat : SplatWeights,
      ridge_splat : SplatWeights,
      soffit_splat : SplatWeights

    # Builds floor/porch deck slabs, skirt beams, porch posts, porch railing sockets,
    # and automatic foundations (stone plinth OR X-braced over-water timber stilts).
    def self.build_deck_and_foundation(
      deck_loops : Array(BoundaryLoop),
      enclosed_loops : Array(BoundaryLoop),
      y_floor : Float32,
      story_height : Float32,
      story_index : Int32,
      theme : BuildingTheme,
      doc : BuildingDocument,
      floor_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      height_sampler : Proc(Float32, Float32, Float32)?,
      water_y : Float32?,
    ) : Nil
      deck_splat = SplatWeights.from_array(doc.floor_splat)
      beam_splat = SplatWeights::LAYER0.blend(SplatWeights::LAYER3, 0.25_f32)
      thick = theme.deck_thickness
      up = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)

      deck_loops.each_with_index do |loop, loop_idx|
        verts = loop.vertices
        next if verts.size < 3

        floor_mesh.add_polygon_cap(verts, y_floor, deck_splat, upward: true)
        floor_mesh.add_polygon_cap(verts, y_floor - thick, beam_splat, upward: false)
        emit_deck_fascia(loop, y_floor, thick, beam_splat, up, floor_mesh)

        if story_index == 0
          build_foundation(loop, y_floor - thick, doc, floor_mesh, height_sampler, water_y, beam_splat)
        end

        next unless doc.porch_railings?
        emit_porch_posts_and_railings(loop, loop_idx, enclosed_loops, y_floor, story_height, story_index, doc, beam_splat, floor_mesh, sockets)
      end
    end

    # Builds a procedural roof over a story's bounding footprint.
    def self.build_roof(
      loop : BoundaryLoop,
      y_eave : Float32,
      story_index : Int32,
      theme : BuildingTheme,
      doc : BuildingDocument,
      roof_mesh : MeshBuilder,
      trim_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      *,
      style_override : RoofStyle? = nil,
    ) : Nil
      style = style_override || doc.roof_style || theme.default_roof_style
      pitch_deg = doc.roof_pitch_deg || theme.roof_pitch_deg
      flare = doc.roof_flare || theme.roof_flare
      roof_splat = SplatWeights.from_array(doc.roof_splat)

      case style
      when RoofStyle::Conical
        build_conical_roof(loop, y_eave, story_index, pitch_deg, flare, theme, roof_mesh, sockets, roof_splat)
      when RoofStyle::FlatParapet
        build_flat_parapet_roof(loop, y_eave, roof_mesh, trim_mesh, roof_splat)
      when RoofStyle::Hip
        build_hip_roof(loop, y_eave, story_index, pitch_deg, flare, theme, roof_mesh, sockets, roof_splat)
      when RoofStyle::TieredGable
        build_gable_roof(loop, y_eave, story_index, pitch_deg, flare, theme, doc, roof_mesh, trim_mesh, sockets, roof_splat, tiered: true)
      else
        eff_flare = gable_flare_for(style, flare)
        build_gable_roof(loop, y_eave, story_index, pitch_deg, eff_flare, theme, doc, roof_mesh, trim_mesh, sockets, roof_splat, tiered: false)
      end
    end

    # Builds a sweeping lower-tier pagoda/veranda skirt roof over a wider lower
    # story that steps back to a narrower upper story above it.
    def self.build_skirt_roof(
      loop : BoundaryLoop,
      y_eave : Float32,
      theme : BuildingTheme,
      doc : BuildingDocument,
      roof_mesh : MeshBuilder,
    ) : Nil
      outer = WangGrid.offset_polygon(loop.vertices, theme.eave_overhang)
      inner = WangGrid.offset_polygon(loop.vertices, -theme.cell_size * 0.72_f32)
      return if outer.size < 3 || inner.size != outer.size

      center = loop.centroid
      roof_splat = SplatWeights.from_array(doc.roof_splat)
      eave_splat = roof_splat.blend(SplatWeights::LAYER2, 0.62_f32)
      flare = doc.roof_flare || theme.roof_flare
      skirt_rise = ::Math.min(1.45_f32, theme.cell_size * 0.62_f32)
      roof_thick = 0.20_f32
      rings = 3

      rings.times do |ring_idx|
        t0 = ring_idx.to_f32 / rings.to_f32
        t1 = (ring_idx + 1).to_f32 / rings.to_f32
        y0 = y_eave + (1_f32 - t0) * skirt_rise - flare * skirt_rise * t0 * (1_f32 - t0)
        y1 = y_eave + (1_f32 - t1) * skirt_rise - flare * skirt_rise * t1 * (1_f32 - t1)
        c0 = roof_splat.blend(eave_splat, t0)
        c1 = roof_splat.blend(eave_splat, t1)

        outer.size.times do |idx|
          nxt = (idx + 1) % outer.size
          a0 = inner[idx].lerp(outer[idx], t0)
          b0 = inner[nxt].lerp(outer[nxt], t0)
          a1 = inner[idx].lerp(outer[idx], t1)
          b1 = inner[nxt].lerp(outer[nxt], t1)
          seg_len = a1.distance(b1)
          out_dir = (a1.lerp(b1, 0.5_f32) - center).normalized
          hint = Garnet::Math::Vec3.new(out_dir.x * 0.45_f32, 1_f32, out_dir.z * 0.45_f32)
          roof_mesh.add_quad(
            Garnet::Math::Vec3.new(a0.x, y0, a0.z),
            Garnet::Math::Vec3.new(b0.x, y0, b0.z),
            Garnet::Math::Vec3.new(b1.x, y1, b1.z),
            Garnet::Math::Vec3.new(a1.x, y1, a1.z),
            {0_f32, t0 * 2.2_f32}, {seg_len, t0 * 2.2_f32}, {seg_len, t1 * 2.2_f32}, {0_f32, t1 * 2.2_f32},
            c0, c0, c1, c1, hint
          )
          next unless ring_idx == rings - 1
          eave_hint = Garnet::Math::Vec3.new(out_dir.x, -0.1_f32, out_dir.z)
          roof_mesh.add_quad(
            Garnet::Math::Vec3.new(a1.x, y1 - roof_thick, a1.z),
            Garnet::Math::Vec3.new(b1.x, y1 - roof_thick, b1.z),
            Garnet::Math::Vec3.new(b1.x, y1, b1.z),
            Garnet::Math::Vec3.new(a1.x, y1, a1.z),
            {0_f32, 0_f32}, {seg_len, 0_f32}, {seg_len, roof_thick}, {0_f32, roof_thick},
            SplatWeights::LAYER3, SplatWeights::LAYER3, SplatWeights::LAYER3, SplatWeights::LAYER3, eave_hint
          )
        end
      end

      roof_mesh.add_polygon_cap(outer, y_eave - roof_thick, SplatWeights::LAYER1, upward: false)
    end

    private def self.gable_flare_for(style : RoofStyle, flare : Float32) : Float32
      return ::Math.max(0.28_f32, flare) if style.flared_pacific?
      style.gable? ? 0.06_f32 : 0.0_f32
    end

    # Builds solid stepped staircases from deck elevation cleanly down to sampled terrain.
    def self.build_stairs(
      doc : BuildingDocument,
      theme : BuildingTheme,
      floor_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      height_sampler : Proc(Float32, Float32, Float32)?,
    ) : Nil
      doc.stairs.each_with_index do |stair, idx|
        build_single_stair(stair, idx, doc, theme, floor_mesh, sockets, height_sampler)
      end
    end

    private def self.emit_deck_fascia(
      loop : BoundaryLoop,
      y_floor : Float32,
      thick : Float32,
      beam_splat : SplatWeights,
      up : Garnet::Math::Vec3,
      floor_mesh : MeshBuilder,
    ) : Nil
      loop.edges.each do |edge|
        len = edge.length
        next if len < 0.05_f32
        n3 = Garnet::Math::Vec3.new(edge.normal.x, 0_f32, edge.normal.z)
        t3 = Garnet::Math::Vec3.new(edge.tangent.x, 0_f32, edge.tangent.z)
        mid = edge.midpoint
        floor_mesh.add_oriented_box(
          Garnet::Math::Vec3.new(mid.x, y_floor - thick * 0.5_f32, mid.z),
          t3, up, n3, len + 0.06_f32, thick + 0.04_f32, 0.14_f32, beam_splat
        )
      end
    end

    private def self.emit_porch_posts_and_railings(
      loop : BoundaryLoop,
      loop_idx : Int32,
      enclosed_loops : Array(BoundaryLoop),
      y_floor : Float32,
      story_height : Float32,
      story_index : Int32,
      doc : BuildingDocument,
      beam_splat : SplatWeights,
      floor_mesh : MeshBuilder,
      sockets : Array(PropSocket),
    ) : Nil
      loop.edges.each_with_index do |edge, e_idx|
        next if edge_covered_by_loops?(edge, enclosed_loops)
        len = edge.length
        next if len < 0.45_f32

        n3 = Garnet::Math::Vec3.new(edge.normal.x, 0_f32, edge.normal.z)
        t3 = Garnet::Math::Vec3.new(edge.tangent.x, 0_f32, edge.tangent.z)
        post_count = ::Math.max(1, (len / 2.4_f32).round.to_i)

        (0..post_count).each do |post_idx|
          frac = post_idx.to_f32 / post_count.to_f32
          pt = edge.start_pt.lerp(edge.end_pt, frac)
          next if near_stair_entry?(pt, doc.stairs, story_index, 0.7_f32)
          floor_mesh.add_piling(
            pt.x - edge.normal.x * 0.10_f32, pt.z - edge.normal.z * 0.10_f32,
            y_floor, y_floor + story_height, 0.10_f32, 0.09_f32, beam_splat, beam_splat, sides: 6
          )
          next unless post_idx == 0 || post_idx == post_count
          sockets << PropSocket.new(
            id: "s#{story_index}_l#{loop_idx}_pe#{e_idx}_post#{post_idx}",
            tag: "porch:post",
            position: Garnet::Math::Vec3.new(pt.x - edge.normal.x * 0.10_f32, y_floor, pt.z - edge.normal.z * 0.10_f32),
            normal: n3, tangent: t3, width: 0.28_f32, height: story_height, depth: 0.28_f32, story: story_index
          )
        end

        post_count.times do |bay_idx|
          a = edge.start_pt.lerp(edge.end_pt, bay_idx.to_f32 / post_count.to_f32)
          b = edge.start_pt.lerp(edge.end_pt, (bay_idx + 1).to_f32 / post_count.to_f32)
          mid = a.lerp(b, 0.5_f32)
          bay_len = a.distance(b)
          next if bay_len < 0.5_f32 || near_stair_entry?(mid, doc.stairs, story_index, 1.15_f32)

          sockets << PropSocket.new(
            id: "s#{story_index}_l#{loop_idx}_pe#{e_idx}_rail#{bay_idx}",
            tag: "porch:railing",
            position: Garnet::Math::Vec3.new(mid.x - edge.normal.x * 0.08_f32, y_floor, mid.z - edge.normal.z * 0.08_f32),
            normal: n3, tangent: t3, width: bay_len - 0.16_f32, height: 0.92_f32, depth: 0.18_f32, story: story_index
          )
        end
      end
    end

    private def self.build_single_stair(
      stair : StairSpec,
      idx : Int32,
      doc : BuildingDocument,
      theme : BuildingTheme,
      floor_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      height_sampler : Proc(Float32, Float32, Float32)?,
    ) : Nil
      y_top = doc.base_elevation + stair.from_story.to_f32 * theme.story_height
      dir = stair.outward_dir
      right = Vec2XZ.new(dir.z, -dir.x)
      f3 = Garnet::Math::Vec3.new(dir.x, 0_f32, dir.z)
      r3 = Garnet::Math::Vec3.new(right.x, 0_f32, right.z)
      up = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)

      probe_x = stair.x + dir.x * 2.1_f32
      probe_z = stair.z + dir.z * 2.1_f32
      y_bot = stair.target_y || (height_sampler ? height_sampler.call(probe_x, probe_z) : 0_f32)
      rise = y_top - y_bot
      return if rise < 0.15_f32

      steps = ::Math.max(2, (rise / 0.24_f32).ceil.to_i)
      step_h = rise / steps.to_f32
      step_d = stair.style.grand? ? 0.36_f32 : 0.30_f32
      run = steps.to_f32 * step_d

      if stair.use_prop?
        sockets << PropSocket.new(
          id: "stair_#{idx}",
          tag: "stair:flight",
          position: Garnet::Math::Vec3.new(stair.x + dir.x * (run * 0.5_f32), y_bot, stair.z + dir.z * (run * 0.5_f32)),
          normal: f3, tangent: r3, width: stair.width, height: rise, depth: run, story: stair.from_story
        )
        return
      end

      splat = stair.style.stone? ? SplatWeights::LAYER1 : SplatWeights::LAYER0
      steps.times do |step_idx|
        t_y = y_top - (step_idx.to_f32 + 0.5_f32) * step_h
        t_d = (step_idx.to_f32 + 0.5_f32) * step_d
        tread_h = stair.style.stone? ? (t_y - y_bot + step_h * 0.5_f32) : (step_h * 0.55_f32)
        tread_cy = stair.style.stone? ? (y_bot + tread_h * 0.5_f32) : t_y
        floor_mesh.add_oriented_box(
          Garnet::Math::Vec3.new(stair.x + dir.x * t_d, tread_cy, stair.z + dir.z * t_d),
          r3, up, f3, stair.width, tread_h, step_d + 0.04_f32,
          splat.blend(SplatWeights::LAYER3, (step_idx.to_f32 / steps.to_f32) * 0.35_f32)
        )
      end

      {-0.5_f32, 0.5_f32}.each do |side_sign|
        lat = side_sign * (stair.width * 0.5_f32 + 0.05_f32)
        p_top = Garnet::Math::Vec3.new(stair.x + right.x * lat, y_top - 0.10_f32, stair.z + right.z * lat)
        p_bot = Garnet::Math::Vec3.new(stair.x + right.x * lat + dir.x * run, y_bot - 0.05_f32, stair.z + right.z * lat + dir.z * run)
        floor_mesh.add_strut(p_top, p_bot, 0.14_f32, splat)
        floor_mesh.add_strut(
          Garnet::Math::Vec3.new(p_top.x, y_top + 0.88_f32, p_top.z),
          Garnet::Math::Vec3.new(p_bot.x, y_bot + 0.88_f32, p_bot.z),
          0.09_f32, SplatWeights::LAYER0
        )
        floor_mesh.add_piling(p_bot.x, p_bot.z, y_bot - 0.25_f32, y_bot + 0.96_f32, 0.08_f32, 0.075_f32, splat, splat, sides: 6)
        floor_mesh.add_piling(p_top.x, p_top.z, y_top - 0.15_f32, y_top + 0.96_f32, 0.08_f32, 0.075_f32, splat, splat, sides: 6)
      end
    end

    private def self.build_foundation(
      loop : BoundaryLoop,
      y_deck_bottom : Float32,
      doc : BuildingDocument,
      floor_mesh : MeshBuilder,
      height_sampler : Proc(Float32, Float32, Float32)?,
      water_y : Float32?,
      beam_splat : SplatWeights,
    ) : Nil
      min_ground = loop.vertices.min_of { |vert| height_sampler ? height_sampler.call(vert.x, vert.z) : 0_f32 }
      style = resolve_foundation_style(doc.foundation, min_ground, y_deck_bottom, water_y)

      if style.water_stilts?
        build_water_stilts(loop, y_deck_bottom, floor_mesh, height_sampler, beam_splat, SplatWeights::LAYER3)
      else
        build_stone_plinth(loop, y_deck_bottom, min_ground, style, floor_mesh, SplatWeights::LAYER1, SplatWeights::LAYER3)
      end
    end

    private def self.resolve_foundation_style(
      requested : FoundationStyle,
      min_ground : Float32,
      y_deck_bottom : Float32,
      water_y : Float32?,
    ) : FoundationStyle
      return requested unless requested.auto?
      over_water = water_y && min_ground < water_y + 0.25_f32
      high_elevated = (y_deck_bottom - min_ground) > 0.85_f32
      (over_water || high_elevated) ? FoundationStyle::WaterStilts : FoundationStyle::StoneBase
    end

    private def self.build_water_stilts(
      loop : BoundaryLoop,
      y_deck_bottom : Float32,
      floor_mesh : MeshBuilder,
      height_sampler : Proc(Float32, Float32, Float32)?,
      beam_splat : SplatWeights,
      wet_splat : SplatWeights,
    ) : Nil
      piling_pts = [] of Vec2XZ
      loop.edges.each do |edge|
        segs = ::Math.max(1, (edge.length / 2.2_f32).round.to_i)
        segs.times do |seg_idx|
          pt = edge.start_pt.lerp(edge.end_pt, seg_idx.to_f32 / segs.to_f32)
          piling_pts << (pt - edge.normal * 0.18_f32)
        end
      end

      piling_pts.each_with_index do |piling_pt, idx|
        gy = height_sampler ? height_sampler.call(piling_pt.x, piling_pt.z) : (y_deck_bottom - 1.8_f32)
        y_bot = ::Math.min(gy - 0.85_f32, y_deck_bottom - 0.6_f32)
        floor_mesh.add_piling(piling_pt.x, piling_pt.z, y_bot, y_deck_bottom + 0.05_f32, 0.16_f32, 0.13_f32, wet_splat, beam_splat, sides: 8)

        nxt = piling_pts[(idx + 1) % piling_pts.size]
        dist = piling_pt.distance(nxt)
        next unless dist > 0.7_f32 && dist < 3.6_f32
        ny = height_sampler ? height_sampler.call(nxt.x, nxt.z) : (y_deck_bottom - 1.8_f32)
        brace_low = ::Math.max(::Math.min(gy, ny) + 0.15_f32, y_deck_bottom - 1.65_f32)
        brace_high = y_deck_bottom - 0.14_f32
        next unless brace_high - brace_low > 0.45_f32

        a_low = Garnet::Math::Vec3.new(piling_pt.x, brace_low, piling_pt.z)
        a_high = Garnet::Math::Vec3.new(piling_pt.x, brace_high, piling_pt.z)
        b_low = Garnet::Math::Vec3.new(nxt.x, brace_low, nxt.z)
        b_high = Garnet::Math::Vec3.new(nxt.x, brace_high, nxt.z)
        floor_mesh.add_strut(a_low, b_high, 0.085_f32, beam_splat)
        floor_mesh.add_strut(a_high, b_low, 0.085_f32, beam_splat)
        floor_mesh.add_strut(a_low, b_low, 0.095_f32, wet_splat)
      end

      center = loop.centroid
      gy_c = height_sampler ? height_sampler.call(center.x, center.z) : (y_deck_bottom - 1.8_f32)
      floor_mesh.add_piling(center.x, center.z, ::Math.min(gy_c - 0.85_f32, y_deck_bottom - 0.6_f32), y_deck_bottom + 0.05_f32, 0.18_f32, 0.15_f32, wet_splat, beam_splat, sides: 8)
    end

    private def self.build_stone_plinth(
      loop : BoundaryLoop,
      y_deck_bottom : Float32,
      min_ground : Float32,
      style : FoundationStyle,
      floor_mesh : MeshBuilder,
      stone_splat : SplatWeights,
      wet_splat : SplatWeights,
    ) : Nil
      verts = loop.vertices
      y_skirt_bottom = ::Math.min(min_ground - 0.75_f32, y_deck_bottom - 0.45_f32)
      top_poly = WangGrid.offset_polygon(verts, 0.06_f32)
      bot_poly = WangGrid.offset_polygon(verts, style.stone_base? ? 0.24_f32 : 0.10_f32)
      h_skirt = y_deck_bottom - y_skirt_bottom

      top_poly.size.times do |idx|
        nxt = (idx + 1) % top_poly.size
        t0, t1 = top_poly[idx], top_poly[nxt]
        b0, b1 = bot_poly[idx], bot_poly[nxt]
        seg_len = t0.distance(t1)
        dir = (t1 - t0).normalized
        hint = Garnet::Math::Vec3.new(dir.z, 0.12_f32, -dir.x)
        floor_mesh.add_quad(
          Garnet::Math::Vec3.new(b0.x, y_skirt_bottom, b0.z),
          Garnet::Math::Vec3.new(b1.x, y_skirt_bottom, b1.z),
          Garnet::Math::Vec3.new(t1.x, y_deck_bottom, t1.z),
          Garnet::Math::Vec3.new(t0.x, y_deck_bottom, t0.z),
          {0_f32, 0_f32}, {seg_len, 0_f32}, {seg_len, h_skirt}, {0_f32, h_skirt},
          wet_splat, wet_splat, stone_splat, stone_splat, hint
        )
      end
    end

    private def self.gable_world(ctx : GableContext, ridge_coord : Float32, slope_coord : Float32, y_val : Float32) : Garnet::Math::Vec3
      if ctx.ridge_along_x
        Garnet::Math::Vec3.new(ctx.cx + ridge_coord, y_val, ctx.cz + slope_coord)
      else
        Garnet::Math::Vec3.new(ctx.cx + slope_coord, y_val, ctx.cz + ridge_coord)
      end
    end

    private def self.gable_profile_y(ctx : GableContext, slope_u : Float32, ridge_abs : Float32) : Float32
      linear_h = (1_f32 - slope_u) * ctx.ridge_h
      sag = ctx.flare * ctx.ridge_h * (slope_u * (1_f32 - slope_u)) * 1.45_f32
      gable_lift = ctx.flare * 0.42_f32 * (ridge_abs * ridge_abs) * (1_f32 - slope_u * 0.65_f32)
      ctx.y_eave + linear_h - sag + gable_lift
    end

    private def self.build_gable_roof(
      loop : BoundaryLoop,
      y_eave : Float32,
      story_index : Int32,
      pitch_deg : Float32,
      flare : Float32,
      theme : BuildingTheme,
      doc : BuildingDocument,
      roof_mesh : MeshBuilder,
      trim_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      roof_splat : SplatWeights,
      *,
      tiered : Bool,
    ) : Nil
      min_x, max_x, min_z, max_z = loop.bounds_xz
      span_x = max_x - min_x
      span_z = max_z - min_z
      ridge_along_x = case doc.roof_ridge_axis.downcase
                      when "x", "east", "west"   then true
                      when "z", "north", "south" then false
                      else                            span_x >= span_z
                      end
      overhang = theme.eave_overhang
      half_ridge = (ridge_along_x ? span_x : span_z) * 0.5_f32 + overhang * 0.85_f32
      half_slope = (ridge_along_x ? span_z : span_x) * 0.5_f32 + overhang
      ridge_h = (half_slope.to_f64 * ::Math.tan(pitch_deg.to_f64 * ::Math::PI / 180.0)).to_f32.clamp(1.2_f32, 5.4_f32)

      ctx = GableContext.new(
        (min_x + max_x) * 0.5_f32, (min_z + max_z) * 0.5_f32, span_x, span_z,
        ridge_along_x, half_ridge, half_slope, y_eave, ridge_h, flare, 0.24_f32,
        roof_splat,
        roof_splat.blend(SplatWeights::LAYER1, 0.35_f32),
        roof_splat.blend(SplatWeights::LAYER2, 0.65_f32),
        SplatWeights::LAYER3,
        SplatWeights::LAYER1
      )

      emit_gable_slopes(ctx, roof_mesh)
      emit_gable_ends_and_ridge(ctx, story_index, roof_mesh, trim_mesh, sockets)
      emit_gable_crown_tier(ctx, roof_mesh) if tiered
    end

    private def self.emit_gable_slopes(ctx : GableContext, roof_mesh : MeshBuilder) : Nil
      u_steps = 6
      v_steps = 6
      {-1_f32, 1_f32}.each do |side_sign|
        hint_up = Garnet::Math::Vec3.new(ctx.ridge_along_x ? 0_f32 : side_sign * 0.5_f32, 1_f32, ctx.ridge_along_x ? side_sign * 0.5_f32 : 0_f32)
        eave_hint = Garnet::Math::Vec3.new(ctx.ridge_along_x ? 0_f32 : side_sign, -0.15_f32, ctx.ridge_along_x ? side_sign : 0_f32)
        v_steps.times do |v_idx|
          va = -1_f32 + (v_idx.to_f32 / v_steps.to_f32) * 2_f32
          vb = -1_f32 + ((v_idx + 1).to_f32 / v_steps.to_f32) * 2_f32
          ra, rb = va * ctx.half_ridge, vb * ctx.half_ridge
          u_steps.times do |u_idx|
            ua = u_idx.to_f32 / u_steps.to_f32
            ub = (u_idx + 1).to_f32 / u_steps.to_f32
            sa, sb = ua * ctx.half_slope * side_sign, ub * ctx.half_slope * side_sign
            p00 = gable_world(ctx, ra, sa, gable_profile_y(ctx, ua, va.abs.to_f32))
            p10 = gable_world(ctx, rb, sa, gable_profile_y(ctx, ua, vb.abs.to_f32))
            p11 = gable_world(ctx, rb, sb, gable_profile_y(ctx, ub, vb.abs.to_f32))
            p01 = gable_world(ctx, ra, sb, gable_profile_y(ctx, ub, va.abs.to_f32))
            c_top = slope_splat(ctx, ua)
            c_bot = slope_splat(ctx, ub)

            roof_mesh.add_quad(p00, p10, p11, p01, {ra, ua * ctx.half_slope}, {rb, ua * ctx.half_slope}, {rb, ub * ctx.half_slope}, {ra, ub * ctx.half_slope}, c_top, c_top, c_bot, c_bot, hint_up)
            roof_mesh.add_quad(
              Garnet::Math::Vec3.new(p00.x, p00.y - ctx.roof_thick, p00.z),
              Garnet::Math::Vec3.new(p01.x, p01.y - ctx.roof_thick, p01.z),
              Garnet::Math::Vec3.new(p11.x, p11.y - ctx.roof_thick, p11.z),
              Garnet::Math::Vec3.new(p10.x, p10.y - ctx.roof_thick, p10.z),
              {ra, ua * ctx.half_slope}, {ra, ub * ctx.half_slope}, {rb, ub * ctx.half_slope}, {rb, ua * ctx.half_slope},
              ctx.soffit_splat, ctx.soffit_splat, ctx.soffit_splat, ctx.soffit_splat, hint_up * -1_f32
            )
            next unless u_idx == u_steps - 1
            roof_mesh.add_quad(
              Garnet::Math::Vec3.new(p01.x, p01.y - ctx.roof_thick, p01.z),
              Garnet::Math::Vec3.new(p11.x, p11.y - ctx.roof_thick, p11.z),
              p11, p01,
              {ra, 0_f32}, {rb, 0_f32}, {rb, ctx.roof_thick}, {ra, ctx.roof_thick},
              ctx.eave_splat, ctx.eave_splat, ctx.eave_splat, ctx.eave_splat, eave_hint
            )
          end
        end
      end
    end

    private def self.slope_splat(ctx : GableContext, slope_u : Float32) : SplatWeights
      return ctx.roof_splat if slope_u < 0.25_f32
      slope_u < 0.72_f32 ? ctx.mid_splat : ctx.eave_splat
    end

    private def self.emit_gable_ends_and_ridge(
      ctx : GableContext,
      story_index : Int32,
      roof_mesh : MeshBuilder,
      trim_mesh : MeshBuilder,
      sockets : Array(PropSocket),
    ) : Nil
      u_steps = 6
      {-1_f32, 1_f32}.each_with_index do |end_sign, end_idx|
        r_wall = (ctx.ridge_along_x ? ctx.span_x : ctx.span_z) * 0.5_f32 * end_sign
        r_eave = ctx.half_ridge * end_sign
        end_n = ctx.ridge_along_x ? Garnet::Math::Vec3.new(end_sign, 0_f32, 0_f32) : Garnet::Math::Vec3.new(0_f32, 0_f32, end_sign)

        peak_y = gable_profile_y(ctx, 0_f32, 0.85_f32) - ctx.roof_thick * 0.6_f32
        half_wall = (ctx.ridge_along_x ? ctx.span_z : ctx.span_x) * 0.5_f32
        trim_mesh.add_tri(
          gable_world(ctx, r_wall, -half_wall, ctx.y_eave - 0.05_f32),
          gable_world(ctx, r_wall, half_wall, ctx.y_eave - 0.05_f32),
          gable_world(ctx, r_wall, 0_f32, peak_y),
          {-half_wall, 0_f32}, {half_wall, 0_f32}, {0_f32, peak_y - ctx.y_eave},
          SplatWeights::LAYER1, SplatWeights::LAYER1, SplatWeights::LAYER1, end_n
        )

        {-1_f32, 1_f32}.each do |side_sign|
          u_steps.times do |u_idx|
            ua = u_idx.to_f32 / u_steps.to_f32
            ub = (u_idx + 1).to_f32 / u_steps.to_f32
            pa = gable_world(ctx, r_eave, ua * ctx.half_slope * side_sign, gable_profile_y(ctx, ua, 1_f32) - ctx.roof_thick * 0.5_f32)
            pb = gable_world(ctx, r_eave, ub * ctx.half_slope * side_sign, gable_profile_y(ctx, ub, 1_f32) - ctx.roof_thick * 0.5_f32)
            roof_mesh.add_strut(pa, pb, 0.22_f32, ctx.ridge_splat)
          end
        end

        peak_pos = gable_world(ctx, r_eave, 0_f32, gable_profile_y(ctx, 0_f32, 1_f32) + 0.05_f32)
        tan_end = Garnet::Math::Vec3.new(-end_n.z, 0_f32, end_n.x)
        sockets << PropSocket.new(
          id: "s#{story_index}_gable_finial_#{end_idx}",
          tag: "roof:finial",
          position: peak_pos, normal: end_n, tangent: tan_end,
          width: 0.9_f32, height: 1.25_f32, depth: 0.9_f32, story: story_index
        )
      end

      v_steps = 6
      v_steps.times do |v_idx|
        va = -1_f32 + (v_idx.to_f32 / v_steps.to_f32) * 2_f32
        vb = -1_f32 + ((v_idx + 1).to_f32 / v_steps.to_f32) * 2_f32
        pa = gable_world(ctx, va * ctx.half_ridge, 0_f32, gable_profile_y(ctx, 0_f32, va.abs.to_f32) + 0.06_f32)
        pb = gable_world(ctx, vb * ctx.half_ridge, 0_f32, gable_profile_y(ctx, 0_f32, vb.abs.to_f32) + 0.06_f32)
        roof_mesh.add_strut(pa, pb, 0.26_f32, ctx.ridge_splat)
      end
    end

    private def self.emit_gable_crown_tier(ctx : GableContext, roof_mesh : MeshBuilder) : Nil
      crown_y = ctx.y_eave + ctx.ridge_h * 0.56_f32
      crown_ridge = ctx.half_ridge * 0.62_f32
      crown_slope = ctx.half_slope * 0.52_f32
      crown_h = ctx.ridge_h * 0.58_f32
      {-1_f32, 1_f32}.each do |side_sign|
        p00 = gable_world(ctx, -crown_ridge, 0_f32, crown_y + crown_h)
        p10 = gable_world(ctx, crown_ridge, 0_f32, crown_y + crown_h)
        p11 = gable_world(ctx, crown_ridge, crown_slope * side_sign, crown_y)
        p01 = gable_world(ctx, -crown_ridge, crown_slope * side_sign, crown_y)
        hint = Garnet::Math::Vec3.new(ctx.ridge_along_x ? 0_f32 : side_sign * 0.5_f32, 1_f32, ctx.ridge_along_x ? side_sign * 0.5_f32 : 0_f32)
        roof_mesh.add_quad(p00, p10, p11, p01, {0_f32, 0_f32}, {crown_ridge * 2_f32, 0_f32}, {crown_ridge * 2_f32, crown_slope}, {0_f32, crown_slope}, ctx.roof_splat, ctx.roof_splat, ctx.eave_splat, ctx.eave_splat, hint)
      end
      roof_mesh.add_strut(
        gable_world(ctx, -crown_ridge - 0.15_f32, 0_f32, crown_y + crown_h + 0.06_f32),
        gable_world(ctx, crown_ridge + 0.15_f32, 0_f32, crown_y + crown_h + 0.06_f32),
        0.24_f32, ctx.ridge_splat
      )
    end

    private def self.build_hip_roof(
      loop : BoundaryLoop,
      y_eave : Float32,
      story_index : Int32,
      pitch_deg : Float32,
      flare : Float32,
      theme : BuildingTheme,
      roof_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      roof_splat : SplatWeights,
    ) : Nil
      outer = WangGrid.offset_polygon(loop.vertices, theme.eave_overhang)
      center = loop.centroid
      max_r = outer.max_of(&.distance(center))
      peak_h = (max_r.to_f64 * ::Math.tan(pitch_deg.to_f64 * ::Math::PI / 180.0) * 0.72).to_f32.clamp(1.2_f32, 4.8_f32)
      eave_splat = roof_splat.blend(SplatWeights::LAYER2, 0.55_f32)

      rings = 4
      rings.times do |ring_idx|
        t0 = ring_idx.to_f32 / rings.to_f32
        t1 = (ring_idx + 1).to_f32 / rings.to_f32
        y0 = y_eave + (1_f32 - t0) * peak_h - flare * peak_h * t0 * (1_f32 - t0)
        y1 = y_eave + (1_f32 - t1) * peak_h - flare * peak_h * t1 * (1_f32 - t1)
        c0 = roof_splat.blend(eave_splat, t0)
        c1 = roof_splat.blend(eave_splat, t1)

        outer.size.times do |idx|
          nxt = (idx + 1) % outer.size
          a0, b0 = center.lerp(outer[idx], t0), center.lerp(outer[nxt], t0)
          a1, b1 = center.lerp(outer[idx], t1), center.lerp(outer[nxt], t1)
          mid_dir = (a1.lerp(b1, 0.5_f32) - center).normalized
          hint = Garnet::Math::Vec3.new(mid_dir.x * 0.45_f32, 1_f32, mid_dir.z * 0.45_f32)

          if ring_idx == 0
            roof_mesh.add_tri(
              Garnet::Math::Vec3.new(center.x, y0, center.z),
              Garnet::Math::Vec3.new(b1.x, y1, b1.z),
              Garnet::Math::Vec3.new(a1.x, y1, a1.z),
              {0_f32, 0_f32}, {b1.distance(a1), max_r * t1}, {0_f32, max_r * t1}, c0, c1, c1, hint
            )
          else
            seg_len = a1.distance(b1)
            roof_mesh.add_quad(
              Garnet::Math::Vec3.new(a0.x, y0, a0.z),
              Garnet::Math::Vec3.new(b0.x, y0, b0.z),
              Garnet::Math::Vec3.new(b1.x, y1, b1.z),
              Garnet::Math::Vec3.new(a1.x, y1, a1.z),
              {0_f32, max_r * t0}, {seg_len, max_r * t0}, {seg_len, max_r * t1}, {0_f32, max_r * t1}, c0, c0, c1, c1, hint
            )
          end
        end
      end

      roof_mesh.add_polygon_cap(outer, y_eave - 0.08_f32, SplatWeights::LAYER1, upward: false)
      sockets << PropSocket.new(
        id: "s#{story_index}_hip_finial",
        tag: "roof:finial",
        position: Garnet::Math::Vec3.new(center.x, y_eave + peak_h, center.z),
        normal: Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32),
        tangent: Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32),
        width: 0.7_f32, height: 1.0_f32, depth: 0.7_f32, story: story_index
      )
    end

    private def self.build_conical_roof(
      loop : BoundaryLoop,
      y_eave : Float32,
      story_index : Int32,
      pitch_deg : Float32,
      flare : Float32,
      theme : BuildingTheme,
      roof_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      roof_splat : SplatWeights,
    ) : Nil
      center = loop.centroid
      radius = loop.vertices.max_of(&.distance(center)) + theme.eave_overhang * 0.75_f32
      peak_h = (radius.to_f64 * ::Math.tan(pitch_deg.to_f64 * ::Math::PI / 180.0) * 1.15).to_f32.clamp(1.6_f32, 5.2_f32)
      sides = 16
      rings = 5
      eave_splat = roof_splat.blend(SplatWeights::LAYER2, 0.55_f32)

      rings.times do |ring_idx|
        t0 = ring_idx.to_f32 / rings.to_f32
        t1 = (ring_idx + 1).to_f32 / rings.to_f32
        r0, r1 = radius * t0, radius * t1
        y0 = y_eave + (1_f32 - t0) * peak_h - flare * peak_h * t0 * (1_f32 - t0)
        y1 = y_eave + (1_f32 - t1) * peak_h - flare * peak_h * t1 * (1_f32 - t1)
        c0 = roof_splat.blend(eave_splat, t0)
        c1 = roof_splat.blend(eave_splat, t1)

        sides.times do |side_idx|
          a0 = (side_idx.to_f32 / sides.to_f32) * 2_f32 * ::Math::PI.to_f32
          a1 = ((side_idx + 1).to_f32 / sides.to_f32) * 2_f32 * ::Math::PI.to_f32
          ca0, sa0 = ::Math.cos(a0).to_f32, ::Math.sin(a0).to_f32
          ca1, sa1 = ::Math.cos(a1).to_f32, ::Math.sin(a1).to_f32
          hint = Garnet::Math::Vec3.new((ca0 + ca1) * 0.4_f32, 1_f32, (sa0 + sa1) * 0.4_f32)
          p00 = Garnet::Math::Vec3.new(center.x + ca0 * r0, y0, center.z + sa0 * r0)
          p10 = Garnet::Math::Vec3.new(center.x + ca1 * r0, y0, center.z + sa1 * r0)
          p11 = Garnet::Math::Vec3.new(center.x + ca1 * r1, y1, center.z + sa1 * r1)
          p01 = Garnet::Math::Vec3.new(center.x + ca0 * r1, y1, center.z + sa0 * r1)
          if ring_idx == 0
            roof_mesh.add_tri(p00, p11, p01, {0_f32, 0_f32}, {r1 * 0.5_f32, radius * t1}, {0_f32, radius * t1}, c0, c1, c1, hint)
          else
            roof_mesh.add_quad(p00, p10, p11, p01, {0_f32, radius * t0}, {r1 * 0.5_f32, radius * t0}, {r1 * 0.5_f32, radius * t1}, {0_f32, radius * t1}, c0, c0, c1, c1, hint)
          end
        end
      end

      sockets << PropSocket.new(
        id: "s#{story_index}_cone_finial",
        tag: "roof:finial",
        position: Garnet::Math::Vec3.new(center.x, y_eave + peak_h, center.z),
        normal: Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32),
        tangent: Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32),
        width: 0.65_f32, height: 1.0_f32, depth: 0.65_f32, story: story_index
      )
    end

    private def self.build_flat_parapet_roof(
      loop : BoundaryLoop,
      y_eave : Float32,
      roof_mesh : MeshBuilder,
      trim_mesh : MeshBuilder,
      roof_splat : SplatWeights,
    ) : Nil
      roof_mesh.add_polygon_cap(loop.vertices, y_eave, roof_splat, upward: true)
      up = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)
      loop.edges.each do |edge|
        len = edge.length
        next if len < 0.08_f32
        mid = edge.midpoint
        n3 = Garnet::Math::Vec3.new(edge.normal.x, 0_f32, edge.normal.z)
        t3 = Garnet::Math::Vec3.new(edge.tangent.x, 0_f32, edge.tangent.z)
        trim_mesh.add_oriented_box(
          Garnet::Math::Vec3.new(mid.x - edge.normal.x * 0.14_f32, y_eave + 0.42_f32, mid.z - edge.normal.z * 0.14_f32),
          t3, up, n3, len + 0.16_f32, 0.84_f32, 0.30_f32, SplatWeights::LAYER1
        )
      end
    end

    private def self.edge_covered_by_loops?(edge : BoundaryEdge, enclosed_loops : Array(BoundaryLoop)) : Bool
      mid = edge.midpoint
      enclosed_loops.any? do |enc_loop|
        enc_loop.edges.any? do |enc_edge|
          enc_edge.normal.dot(edge.normal) > 0.92_f32 && point_on_segment?(mid, enc_edge.start_pt, enc_edge.end_pt, 0.25_f32)
        end
      end
    end

    private def self.point_on_segment?(pt : Vec2XZ, a : Vec2XZ, b : Vec2XZ, tol : Float32) : Bool
      ab = b - a
      len_sq = ab.x * ab.x + ab.z * ab.z
      return pt.distance(a) <= tol if len_sq < 1e-6_f32
      t = (((pt.x - a.x) * ab.x + (pt.z - a.z) * ab.z) / len_sq).clamp(0_f32, 1_f32)
      proj = Vec2XZ.new(a.x + ab.x * t, a.z + ab.z * t)
      pt.distance(proj) <= tol
    end

    private def self.near_stair_entry?(pt : Vec2XZ, stairs : Array(StairSpec), story : Int32, pad : Float32) : Bool
      stairs.any? do |stair|
        stair.from_story == story && pt.distance(Vec2XZ.new(stair.x, stair.z)) < (stair.width * 0.5_f32 + pad)
      end
    end
  end
end
