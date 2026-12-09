module Garnet::Building
  # Planar 2D wall-opening subdivision, 3D recess extrusion, architectural trim,
  # height-based splat weathering, and micro-prop socket generation.
  module WallBuilder
    record ResolvedOpening,
      x0 : Float32,
      x1 : Float32,
      y0 : Float32,
      y1 : Float32,
      kind : OpeningKind,
      awning : Bool,
      lantern : Bool,
      arch_segments : Int32,
      prop_override : String?

    private record WallContext,
      edge : BoundaryEdge,
      edge_idx : Int32,
      y_base : Float32,
      story_height : Float32,
      len : Float32,
      t2 : Vec2XZ,
      n2 : Vec2XZ,
      t3 : Garnet::Math::Vec3,
      n3 : Garnet::Math::Vec3,
      thick : Float32,
      recess : Float32,
      theme : BuildingTheme

    # Builds all walls, extruded recessed apertures, timber framing posts, and
    # wall-mounted prop sockets for one closed enclosed boundary loop.
    def self.build_loop(
      loop : BoundaryLoop,
      y_base : Float32,
      story_height : Float32,
      theme : BuildingTheme,
      doc : BuildingDocument,
      wall_mesh : MeshBuilder,
      trim_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      rng : DeterministicRng,
    ) : Nil
      edges = loop.edges
      return if edges.empty?

      edges.each_with_index do |edge, edge_idx|
        len = edge.length
        next if len < 0.08_f32

        openings = collect_openings(edge, len, story_height, doc, loop.story, rng)
        build_wall_segment(edge, edge_idx, y_base, story_height, openings, theme, doc, wall_mesh, trim_mesh, sockets)

        prev_edge = edges[(edge_idx - 1) % edges.size]
        if prev_edge.tangent.cross(edge.tangent) > 0.15_f32 && !edge.curved?
          emit_corner_post(edge.start_pt, prev_edge.normal, edge.normal, y_base, story_height, trim_mesh, sockets, loop.story, edge_idx)
        end
      end
    end

    private def self.collect_openings(
      edge : BoundaryEdge,
      len : Float32,
      story_height : Float32,
      doc : BuildingDocument,
      story : Int32,
      rng : DeterministicRng,
    ) : Array(ResolvedOpening)
      return [] of ResolvedOpening if edge.curved?
      side = edge.side_label
      matching = doc.openings.select { |spec| spec.story == story && spec.side.downcase == side }

      result = if !matching.empty? && len >= 1.6_f32
                 resolve_explicit_openings(matching, len, story_height)
               elsif doc.auto_openings? && len >= 2.2_f32
                 resolve_auto_openings(side, len, story_height, doc, story, rng)
               else
                 [] of ResolvedOpening
               end

      result.sort_by(&.x0)
    end

    private def self.resolve_explicit_openings(
      matching : Array(OpeningSpec),
      len : Float32,
      story_height : Float32,
    ) : Array(ResolvedOpening)
      margin = 0.42_f32
      result = [] of ResolvedOpening
      matching.each do |spec|
        center = spec.along <= 1.0_f32 ? spec.along * len : spec.along
        half_w = ::Math.min(spec.width * 0.5_f32, (len - margin * 2_f32) * 0.5_f32)
        next if half_w < 0.35_f32
        cx = center.clamp(margin + half_w, len - margin - half_w)
        y0 = spec.kind.door? || spec.kind.archway? ? 0.02_f32 : spec.sill_height.clamp(0.45_f32, story_height - 0.9_f32)
        y1 = ::Math.min(story_height - 0.36_f32, y0 + spec.height)
        next if y1 - y0 < 0.55_f32
        cand = ResolvedOpening.new(cx - half_w, cx + half_w, y0, y1, spec.kind, spec.awning?, spec.lantern?, spec.arch_segments, spec.prop_override)
        result << cand unless overlaps?(result, cand, 0.32_f32)
      end
      result
    end

    private def self.resolve_auto_openings(
      side : String,
      len : Float32,
      story_height : Float32,
      doc : BuildingDocument,
      story : Int32,
      rng : DeterministicRng,
    ) : Array(ResolvedOpening)
      margin = 0.42_f32
      result = [] of ResolvedOpening
      count = ::Math.min(4, ::Math.max(1, ((len - 0.9_f32) / 2.6_f32).floor.to_i))
      spacing = len / (count + 1).to_f32
      has_ground_door = doc.openings.any? { |spec| spec.story == 0 && spec.kind.door? }

      count.times do |slot|
        cx = spacing * (slot + 1).to_f32
        is_front_door = (story == 0 && side == "south" && slot == count // 2 && !has_ground_door)
        cand = build_auto_opening(cx, len, margin, story_height, is_front_door, rng)
        result << cand if cand && !overlaps?(result, cand, 0.35_f32)
      end
      result
    end

    private def self.build_auto_opening(
      cx : Float32,
      len : Float32,
      margin : Float32,
      story_height : Float32,
      is_front_door : Bool,
      rng : DeterministicRng,
    ) : ResolvedOpening?
      kind = is_front_door ? OpeningKind::Door : OpeningKind::Window
      story_scale = (story_height / 2.85_f32).clamp(0.95_f32, 1.25_f32)
      ow = is_front_door ? (1.25_f32 * story_scale) : ((1.12_f32 + rng.range(-0.06_f32, 0.10_f32)) * story_scale)
      oh = is_front_door ? ::Math.min(2.15_f32 * story_scale, story_height - 0.45_f32) : ::Math.min(1.25_f32 * story_scale, story_height - 1.35_f32)
      y0 = is_front_door ? 0.02_f32 : 0.92_f32
      half_w = ::Math.min(ow * 0.5_f32, (len - margin * 2_f32) * 0.5_f32)
      return nil if half_w < 0.35_f32 || (y0 + oh) > story_height - 0.32_f32
      ResolvedOpening.new(cx - half_w, cx + half_w, y0, y0 + oh, kind, is_front_door, is_front_door, 6, nil)
    end

    private def self.overlaps?(existing : Array(ResolvedOpening), cand : ResolvedOpening, gap : Float32) : Bool
      existing.any? { |other| cand.x0 < other.x1 + gap && cand.x1 > other.x0 - gap }
    end

    private def self.wall_pt(ctx : WallContext, along : Float32, height : Float32, depth_in : Float32) : Garnet::Math::Vec3
      Garnet::Math::Vec3.new(
        ctx.edge.start_pt.x + ctx.t2.x * along - ctx.n2.x * depth_in,
        ctx.y_base + height,
        ctx.edge.start_pt.z + ctx.t2.z * along - ctx.n2.z * depth_in
      )
    end

    private def self.splat_at(ctx : WallContext, height : Float32) : SplatWeights
      splat = ctx.edge.splat
      if height < ctx.theme.base_weather_height
        weight = 1_f32 - (height / ::Math.max(0.05_f32, ctx.theme.base_weather_height))
        splat = splat.blend(SplatWeights::LAYER3, (weight * 0.72_f32).clamp(0_f32, 0.78_f32))
      end
      eave_start = ctx.story_height - ctx.theme.eave_weather_band
      if height > eave_start
        weight = (height - eave_start) / ::Math.max(0.05_f32, ctx.theme.eave_weather_band)
        splat = splat.blend(SplatWeights::LAYER1, (weight * 0.45_f32).clamp(0_f32, 0.5_f32))
      end
      splat
    end

    private def self.emit_wall_patch(
      ctx : WallContext,
      wall_mesh : MeshBuilder,
      u0 : Float32,
      u1 : Float32,
      h0 : Float32,
      h1 : Float32,
    ) : Nil
      return if u1 - u0 < 1e-3_f32 || h1 - h0 < 1e-3_f32
      v_cuts = [h0, h1]
      if ctx.theme.base_weather_height > h0 + 0.08_f32 && ctx.theme.base_weather_height < h1 - 0.08_f32
        v_cuts << ctx.theme.base_weather_height
      end
      eave_h = ctx.story_height - ctx.theme.eave_weather_band
      if eave_h > h0 + 0.08_f32 && eave_h < h1 - 0.08_f32
        v_cuts << eave_h
      end
      v_cuts.sort!

      (v_cuts.size - 1).times do |band|
        ya = v_cuts[band]
        yb = v_cuts[band + 1]
        ca = splat_at(ctx, ya)
        cb = splat_at(ctx, yb)
        wall_mesh.add_quad(
          wall_pt(ctx, u0, ya, 0_f32), wall_pt(ctx, u1, ya, 0_f32),
          wall_pt(ctx, u1, yb, 0_f32), wall_pt(ctx, u0, yb, 0_f32),
          {u0, ya}, {u1, ya}, {u1, yb}, {u0, yb},
          ca, ca, cb, cb, ctx.n3
        )
        wall_mesh.add_quad(
          wall_pt(ctx, u1, ya, ctx.thick), wall_pt(ctx, u0, ya, ctx.thick),
          wall_pt(ctx, u0, yb, ctx.thick), wall_pt(ctx, u1, yb, ctx.thick),
          {u1, ya}, {u0, ya}, {u0, yb}, {u1, yb},
          ca, ca, cb, cb, ctx.n3 * -1_f32
        )
      end
    end

    private def self.build_wall_segment(
      edge : BoundaryEdge,
      edge_idx : Int32,
      y_base : Float32,
      story_height : Float32,
      openings : Array(ResolvedOpening),
      theme : BuildingTheme,
      doc : BuildingDocument,
      wall_mesh : MeshBuilder,
      trim_mesh : MeshBuilder,
      sockets : Array(PropSocket),
    ) : Nil
      t2 = edge.tangent
      n2 = edge.normal
      ctx = WallContext.new(
        edge, edge_idx, y_base, story_height, edge.length, t2, n2,
        Garnet::Math::Vec3.new(t2.x, 0_f32, t2.z),
        Garnet::Math::Vec3.new(n2.x, 0_f32, n2.z),
        theme.wall_thickness, theme.wall_thickness * 0.72_f32, theme
      )

      emit_wall_timber_frame(ctx, openings, doc, trim_mesh)

      cursor = 0_f32
      openings.each_with_index do |opening, op_idx|
        emit_wall_patch(ctx, wall_mesh, cursor, opening.x0, 0_f32, story_height)
        emit_wall_patch(ctx, wall_mesh, opening.x0, opening.x1, 0_f32, opening.y0)
        emit_wall_patch(ctx, wall_mesh, opening.x0, opening.x1, opening.y1, story_height)
        emit_opening_recess_and_sockets(ctx, opening, op_idx, doc, wall_mesh, trim_mesh, sockets)
        cursor = opening.x1
      end
      emit_wall_patch(ctx, wall_mesh, cursor, ctx.len, 0_f32, story_height)
    end

    private def self.emit_wall_timber_frame(
      ctx : WallContext,
      openings : Array(ResolvedOpening),
      doc : BuildingDocument,
      trim_mesh : MeshBuilder,
    ) : Nil
      up = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)
      timber = SplatWeights::LAYER0
      dark_timber = SplatWeights::LAYER0.blend(SplatWeights::LAYER3, 0.30_f32)

      # Heavy sill plate & top eave plate beam
      trim_mesh.add_oriented_box(
        wall_pt(ctx, ctx.len * 0.5_f32, 0.10_f32, -0.04_f32),
        ctx.t3, up, ctx.n3, ctx.len + 0.08_f32, 0.20_f32, 0.14_f32, dark_timber
      )
      trim_mesh.add_oriented_box(
        wall_pt(ctx, ctx.len * 0.5_f32, ctx.story_height - 0.10_f32, -0.05_f32),
        ctx.t3, up, ctx.n3, ctx.len + 0.12_f32, 0.20_f32, 0.16_f32, timber
      )
      return if !doc.timber_framing? || ctx.edge.curved? || ctx.len < 1.5_f32

      # Vertical post-and-beam structural timber pilasters breaking walls into framed bays
      bays = ::Math.max(1, (ctx.len / 2.1_f32).round.to_i)
      (1...bays).each do |bay_idx|
        stud_u = ctx.len * (bay_idx.to_f32 / bays.to_f32)
        next if openings.any? { |op| stud_u > op.x0 - 0.18_f32 && stud_u < op.x1 + 0.18_f32 }
        trim_mesh.add_oriented_box(
          wall_pt(ctx, stud_u, ctx.story_height * 0.5_f32, -0.04_f32),
          ctx.t3, up, ctx.n3, 0.15_f32, ctx.story_height, 0.13_f32, timber
        )
      end

      # Angled wooden knee braces tucked under top eave plate at wall ends
      brace_h = ::Math.min(0.62_f32, ctx.story_height * 0.24_f32)
      if ctx.len >= 2.2_f32
        trim_mesh.add_strut(
          wall_pt(ctx, 0.14_f32, ctx.story_height - 0.12_f32 - brace_h, -0.04_f32),
          wall_pt(ctx, 0.14_f32 + brace_h, ctx.story_height - 0.12_f32, -0.04_f32),
          0.11_f32, timber
        )
        trim_mesh.add_strut(
          wall_pt(ctx, ctx.len - 0.14_f32, ctx.story_height - 0.12_f32 - brace_h, -0.04_f32),
          wall_pt(ctx, ctx.len - 0.14_f32 - brace_h, ctx.story_height - 0.12_f32, -0.04_f32),
          0.11_f32, timber
        )
      end
    end

    private def self.emit_opening_recess_and_sockets(
      ctx : WallContext,
      opening : ResolvedOpening,
      op_idx : Int32,
      doc : BuildingDocument,
      wall_mesh : MeshBuilder,
      trim_mesh : MeshBuilder,
      sockets : Array(PropSocket),
    ) : Nil
      up = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)
      jamb = SplatWeights::LAYER1
      recess = ctx.recess

      # Left & right jambs, sill, header soffit, and recessed interior reveal
      wall_mesh.add_quad(
        wall_pt(ctx, opening.x0, opening.y0, 0_f32), wall_pt(ctx, opening.x0, opening.y0, recess),
        wall_pt(ctx, opening.x0, opening.y1, recess), wall_pt(ctx, opening.x0, opening.y1, 0_f32),
        {0_f32, opening.y0}, {recess, opening.y0}, {recess, opening.y1}, {0_f32, opening.y1},
        jamb, jamb, jamb, jamb, ctx.t3
      )
      wall_mesh.add_quad(
        wall_pt(ctx, opening.x1, opening.y0, recess), wall_pt(ctx, opening.x1, opening.y0, 0_f32),
        wall_pt(ctx, opening.x1, opening.y1, 0_f32), wall_pt(ctx, opening.x1, opening.y1, recess),
        {0_f32, opening.y0}, {recess, opening.y0}, {recess, opening.y1}, {0_f32, opening.y1},
        jamb, jamb, jamb, jamb, ctx.t3 * -1_f32
      )
      wall_mesh.add_quad(
        wall_pt(ctx, opening.x0, opening.y0, 0_f32), wall_pt(ctx, opening.x1, opening.y0, 0_f32),
        wall_pt(ctx, opening.x1, opening.y0, recess), wall_pt(ctx, opening.x0, opening.y0, recess),
        {opening.x0, 0_f32}, {opening.x1, 0_f32}, {opening.x1, recess}, {opening.x0, recess},
        jamb, jamb, jamb, jamb, up
      )
      wall_mesh.add_quad(
        wall_pt(ctx, opening.x0, opening.y1, recess), wall_pt(ctx, opening.x1, opening.y1, recess),
        wall_pt(ctx, opening.x1, opening.y1, 0_f32), wall_pt(ctx, opening.x0, opening.y1, 0_f32),
        {opening.x0, 0_f32}, {opening.x1, 0_f32}, {opening.x1, recess}, {opening.x0, recess},
        jamb, jamb, jamb, jamb, up * -1_f32
      )
      reveal = SplatWeights::LAYER3
      wall_mesh.add_quad(
        wall_pt(ctx, opening.x0, opening.y0, recess), wall_pt(ctx, opening.x1, opening.y0, recess),
        wall_pt(ctx, opening.x1, opening.y1, recess), wall_pt(ctx, opening.x0, opening.y1, recess),
        {opening.x0, opening.y0}, {opening.x1, opening.y0}, {opening.x1, opening.y1}, {opening.x0, opening.y1},
        reveal, reveal, reveal, reveal, ctx.n3, warp: false
      )

      op_cx = (opening.x0 + opening.x1) * 0.5_f32
      op_w = opening.x1 - opening.x0
      op_h = opening.y1 - opening.y0
      trim_mesh.add_oriented_box(
        wall_pt(ctx, op_cx, opening.y1 + 0.06_f32, -0.05_f32),
        ctx.t3, up, ctx.n3, op_w + 0.24_f32, 0.13_f32, 0.18_f32, jamb
      )
      unless opening.kind.door? || opening.kind.archway?
        trim_mesh.add_oriented_box(
          wall_pt(ctx, op_cx, opening.y0 - 0.04_f32, -0.06_f32),
          ctx.t3, up, ctx.n3, op_w + 0.20_f32, 0.10_f32, 0.22_f32, jamb
        )
      end

      emit_opening_sockets(ctx, opening, op_idx, doc, op_cx, op_w, op_h, sockets)
    end

    private def self.emit_opening_sockets(
      ctx : WallContext,
      opening : ResolvedOpening,
      op_idx : Int32,
      doc : BuildingDocument,
      op_cx : Float32,
      op_w : Float32,
      op_h : Float32,
      sockets : Array(PropSocket),
    ) : Nil
      tag = opening_tag(opening.kind)
      socket_y = opening.kind.door? || opening.kind.archway? ? opening.y0 : (opening.y0 + opening.y1) * 0.5_f32
      socket_depth = opening.kind.door? ? 0.04_f32 : 0.03_f32

      sockets << PropSocket.new(
        id: "s#{ctx.edge.story}_e#{ctx.edge_idx}_op#{op_idx}",
        tag: tag,
        position: wall_pt(ctx, op_cx, socket_y, socket_depth),
        normal: ctx.n3,
        tangent: ctx.t3,
        width: op_w,
        height: op_h,
        depth: ctx.recess,
        story: ctx.edge.story,
        preferred_asset: opening.prop_override
      )

      if opening.awning
        sockets << PropSocket.new(
          id: "s#{ctx.edge.story}_e#{ctx.edge_idx}_op#{op_idx}_awning",
          tag: "dress:awning",
          position: wall_pt(ctx, op_cx, opening.y1 + 0.14_f32, -0.04_f32),
          normal: ctx.n3,
          tangent: ctx.t3,
          width: op_w + 0.55_f32,
          height: 0.75_f32,
          depth: 1.05_f32,
          story: ctx.edge.story
        )
      end

      if opening.lantern
        lx = ::Math.min(ctx.len - 0.22_f32, opening.x1 + 0.34_f32)
        sockets << PropSocket.new(
          id: "s#{ctx.edge.story}_e#{ctx.edge_idx}_op#{op_idx}_lantern",
          tag: "dress:lantern",
          position: wall_pt(ctx, lx, ::Math.min(ctx.story_height - 0.32_f32, opening.y1 + 0.02_f32), -0.26_f32),
          normal: ctx.n3,
          tangent: ctx.t3,
          width: 0.35_f32,
          height: 0.55_f32,
          depth: 0.35_f32,
          story: ctx.edge.story
        )
      end

      # Hanging woven ritual/guild banners flanking front doors when enabled
      if doc.banners? && opening.kind.door? && ctx.len >= 3.0_f32
        {-1_f32, 1_f32}.each_with_index do |side_sign, b_idx|
          bx = (op_cx + side_sign * (op_w * 0.5_f32 + 0.65_f32)).clamp(0.45_f32, ctx.len - 0.45_f32)
          sockets << PropSocket.new(
            id: "s#{ctx.edge.story}_e#{ctx.edge_idx}_op#{op_idx}_banner#{b_idx}",
            tag: "dress:banner",
            position: wall_pt(ctx, bx, ::Math.min(ctx.story_height - 0.22_f32, opening.y1 + 0.28_f32), -0.14_f32),
            normal: ctx.n3,
            tangent: ctx.t3,
            width: 0.72_f32,
            height: 1.35_f32,
            depth: 0.16_f32,
            story: ctx.edge.story
          )
        end
      end
    end

    private def self.opening_tag(kind : OpeningKind) : String
      case kind
      when OpeningKind::Door      then "opening:door"
      when OpeningKind::Archway   then "opening:arch"
      when OpeningKind::BayWindow then "opening:bay"
      when OpeningKind::Shopfront then "opening:shopfront"
      else                             "opening:window"
      end
    end

    private def self.emit_corner_post(
      pt : Vec2XZ,
      n_prev : Vec2XZ,
      n_next : Vec2XZ,
      y_base : Float32,
      story_height : Float32,
      trim_mesh : MeshBuilder,
      sockets : Array(PropSocket),
      story : Int32,
      edge_idx : Int32,
    ) : Nil
      out_dir = (n_prev + n_next).normalized
      n3 = Garnet::Math::Vec3.new(out_dir.x, 0_f32, out_dir.z)
      t3 = Garnet::Math::Vec3.new(-out_dir.z, 0_f32, out_dir.x)
      up = Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)

      post_pos = Garnet::Math::Vec3.new(pt.x + out_dir.x * 0.03_f32, y_base + story_height * 0.5_f32, pt.z + out_dir.z * 0.03_f32)
      trim_mesh.add_oriented_box(post_pos, t3, up, n3, 0.22_f32, story_height + 0.06_f32, 0.22_f32, SplatWeights::LAYER1)

      sockets << PropSocket.new(
        id: "s#{story}_corner#{edge_idx}",
        tag: "corner:outer",
        position: Garnet::Math::Vec3.new(pt.x + out_dir.x * 0.06_f32, y_base, pt.z + out_dir.z * 0.06_f32),
        normal: n3,
        tangent: t3,
        width: 0.34_f32,
        height: story_height,
        depth: 0.34_f32,
        story: story
      )
    end
  end
end
