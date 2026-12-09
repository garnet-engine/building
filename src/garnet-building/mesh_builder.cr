module Garnet::Building
  # Allocation-friendly indexed 3D mesh builder producing `Garnet::Graphics::Mesh3D`
  # with continuous metric UVs, outward normals, and per-vertex RGBA splat weights
  # ready for `Garnet::Graphics::Materials3D.building_splat`.
  class MeshBuilder
    getter positions : Array(Float32)
    getter normals : Array(Float32)
    getter uvs : Array(Float32)
    getter colors : Array(Float32)
    getter indices : Array(UInt32)

    property organic_warp : Float32
    property seed : UInt64

    def initialize(@organic_warp : Float32 = 0_f32, @seed : UInt64 = 1_u64)
      @positions = [] of Float32
      @normals = [] of Float32
      @uvs = [] of Float32
      @colors = [] of Float32
      @indices = [] of UInt32
    end

    def empty? : Bool
      @indices.empty?
    end

    def vertex_count : Int32
      @positions.size // 3
    end

    def triangle_count : Int32
      @indices.size // 3
    end

    def add_vertex(
      pos : Garnet::Math::Vec3,
      normal : Garnet::Math::Vec3,
      u : Float32,
      v : Float32,
      splat : SplatWeights,
      *,
      warp : Bool = true,
    ) : UInt32
      idx = vertex_count.to_u32
      p = warp && @organic_warp > 0_f32 ? apply_warp(pos) : pos
      n = normal.length_squared > 1e-8_f32 ? normal.normalized : Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32)
      @positions << p.x << p.y << p.z
      @normals << n.x << n.y << n.z
      @uvs << u << v
      @colors << splat.r << splat.g << splat.b << splat.a
      idx
    end

    def add_triangle_indices(a : UInt32, b : UInt32, c : UInt32) : Nil
      @indices << a << b << c
    end

    # Adds a planar triangle with auto-computed outward normal oriented to match `hint_normal`.
    def add_tri(
      p0 : Garnet::Math::Vec3,
      p1 : Garnet::Math::Vec3,
      p2 : Garnet::Math::Vec3,
      uv0 : {Float32, Float32},
      uv1 : {Float32, Float32},
      uv2 : {Float32, Float32},
      c0 : SplatWeights,
      c1 : SplatWeights,
      c2 : SplatWeights,
      hint_normal : Garnet::Math::Vec3? = nil,
      *,
      warp : Bool = true,
    ) : Nil
      raw_n = (p1 - p0).cross(p2 - p0)
      return if raw_n.length_squared < 1e-10_f32
      n = raw_n.normalized
      if hint = hint_normal
        if n.dot(hint) < 0_f32
          p1, p2 = p2, p1
          uv1, uv2 = uv2, uv1
          c1, c2 = c2, c1
          n = n * -1_f32
        end
      end
      i0 = add_vertex(p0, n, uv0[0], uv0[1], c0, warp: warp)
      i1 = add_vertex(p1, n, uv1[0], uv1[1], c1, warp: warp)
      i2 = add_vertex(p2, n, uv2[0], uv2[1], c2, warp: warp)
      @indices << i0 << i1 << i2
    end

    # Adds a quad `(p0, p1, p2, p3)` wound counter-clockwise when viewed from `hint_normal`.
    def add_quad(
      p0 : Garnet::Math::Vec3,
      p1 : Garnet::Math::Vec3,
      p2 : Garnet::Math::Vec3,
      p3 : Garnet::Math::Vec3,
      uv0 : {Float32, Float32},
      uv1 : {Float32, Float32},
      uv2 : {Float32, Float32},
      uv3 : {Float32, Float32},
      c0 : SplatWeights,
      c1 : SplatWeights,
      c2 : SplatWeights,
      c3 : SplatWeights,
      hint_normal : Garnet::Math::Vec3? = nil,
      *,
      warp : Bool = true,
    ) : Nil
      raw_n = (p1 - p0).cross(p2 - p0)
      raw_n = (p2 - p0).cross(p3 - p0) if raw_n.length_squared < 1e-10_f32
      return if raw_n.length_squared < 1e-10_f32
      n = raw_n.normalized
      flip = false
      if hint = hint_normal
        flip = n.dot(hint) < 0_f32
        n = n * -1_f32 if flip
      end
      i0 = add_vertex(p0, n, uv0[0], uv0[1], c0, warp: warp)
      i1 = add_vertex(p1, n, uv1[0], uv1[1], c1, warp: warp)
      i2 = add_vertex(p2, n, uv2[0], uv2[1], c2, warp: warp)
      i3 = add_vertex(p3, n, uv3[0], uv3[1], c3, warp: warp)
      if flip
        @indices << i0 << i2 << i1
        @indices << i0 << i3 << i2
      else
        @indices << i0 << i1 << i2
        @indices << i0 << i2 << i3
      end
    end

    # Adds an oriented solid rectangular beam/box defined by center, orthonormal
    # right/up/forward axes, and full dimensions `(sx, sy, sz)`.
    def add_oriented_box(
      center : Garnet::Math::Vec3,
      right : Garnet::Math::Vec3,
      up : Garnet::Math::Vec3,
      forward : Garnet::Math::Vec3,
      sx : Float32,
      sy : Float32,
      sz : Float32,
      splat : SplatWeights,
      *,
      uv_scale : Float32 = 1_f32,
      warp : Bool = false,
    ) : Nil
      hx = right * (sx * 0.5_f32)
      hy = up * (sy * 0.5_f32)
      hz = forward * (sz * 0.5_f32)

      # 8 corners
      c000 = center - hx - hy - hz
      c100 = center + hx - hy - hz
      c110 = center + hx + hy - hz
      c010 = center - hx + hy - hz
      c001 = center - hx - hy + hz
      c101 = center + hx - hy + hz
      c111 = center + hx + hy + hz
      c011 = center - hx + hy + hz

      us = sx * uv_scale
      vs = sy * uv_scale
      ws = sz * uv_scale

      # +forward
      add_quad(c001, c101, c111, c011, {0_f32, 0_f32}, {us, 0_f32}, {us, vs}, {0_f32, vs}, splat, splat, splat, splat, forward, warp: warp)
      # -forward
      add_quad(c100, c000, c010, c110, {0_f32, 0_f32}, {us, 0_f32}, {us, vs}, {0_f32, vs}, splat, splat, splat, splat, forward * -1_f32, warp: warp)
      # +right
      add_quad(c101, c100, c110, c111, {0_f32, 0_f32}, {ws, 0_f32}, {ws, vs}, {0_f32, vs}, splat, splat, splat, splat, right, warp: warp)
      # -right
      add_quad(c000, c001, c011, c010, {0_f32, 0_f32}, {ws, 0_f32}, {ws, vs}, {0_f32, vs}, splat, splat, splat, splat, right * -1_f32, warp: warp)
      # +up
      add_quad(c011, c111, c110, c010, {0_f32, 0_f32}, {us, 0_f32}, {us, ws}, {0_f32, ws}, splat, splat, splat, splat, up, warp: warp)
      # -up
      add_quad(c000, c100, c101, c001, {0_f32, 0_f32}, {us, 0_f32}, {us, ws}, {0_f32, ws}, splat, splat, splat, splat, up * -1_f32, warp: warp)
    end

    # Adds a sturdy structural beam connecting `a` to `b` with square cross-section `thickness`.
    def add_strut(
      a : Garnet::Math::Vec3,
      b : Garnet::Math::Vec3,
      thickness : Float32,
      splat : SplatWeights,
      *,
      warp : Bool = false,
    ) : Nil
      delta = b - a
      len = delta.length
      return if len < 1e-4_f32
      dir = delta / len
      ref = dir.y.abs < 0.92_f32 ? Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32) : Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32)
      right = dir.cross(ref).normalized
      up = right.cross(dir).normalized
      center = (a + b) * 0.5_f32
      add_oriented_box(center, right, up, dir, thickness, thickness, len, splat, warp: warp)
    end

    # Adds a vertical tapered timber piling / column between `y_bottom` and `y_top`.
    def add_piling(
      x : Float32,
      z : Float32,
      y_bottom : Float32,
      y_top : Float32,
      radius_bottom : Float32,
      radius_top : Float32,
      bottom_splat : SplatWeights,
      top_splat : SplatWeights,
      *,
      sides : Int32 = 8,
    ) : Nil
      return if y_top <= y_bottom + 1e-4_f32
      height = y_top - y_bottom
      circumference = (2_f32 * ::Math::PI.to_f32) * ((radius_bottom + radius_top) * 0.5_f32)
      sides.times do |i|
        a0 = (i.to_f32 / sides.to_f32) * 2_f32 * ::Math::PI.to_f32
        a1 = ((i + 1).to_f32 / sides.to_f32) * 2_f32 * ::Math::PI.to_f32
        c0 = ::Math.cos(a0).to_f32
        s0 = ::Math.sin(a0).to_f32
        c1 = ::Math.cos(a1).to_f32
        s1 = ::Math.sin(a1).to_f32

        p00 = Garnet::Math::Vec3.new(x + c0 * radius_bottom, y_bottom, z + s0 * radius_bottom)
        p10 = Garnet::Math::Vec3.new(x + c1 * radius_bottom, y_bottom, z + s1 * radius_bottom)
        p11 = Garnet::Math::Vec3.new(x + c1 * radius_top, y_top, z + s1 * radius_top)
        p01 = Garnet::Math::Vec3.new(x + c0 * radius_top, y_top, z + s0 * radius_top)

        u0 = (i.to_f32 / sides.to_f32) * circumference
        u1 = ((i + 1).to_f32 / sides.to_f32) * circumference
        hint = Garnet::Math::Vec3.new((c0 + c1) * 0.5_f32, 0_f32, (s0 + s1) * 0.5_f32)
        add_quad(
          p00, p10, p11, p01,
          {u0, 0_f32}, {u1, 0_f32}, {u1, height}, {u0, height},
          bottom_splat, bottom_splat, top_splat, top_splat,
          hint,
          warp: false
        )
      end
    end

    # Adds a sculpted faceted organic boulder centered at `center` with radii `(rx, ry, rz)`
    # and deterministic jitter for cyclopean stone / shrine foundations.
    def add_boulder(
      center : Garnet::Math::Vec3,
      rx : Float32,
      ry : Float32,
      rz : Float32,
      stone_splat : SplatWeights,
      moss_splat : SplatWeights,
      seed : UInt64,
    ) : Nil
      rng = DeterministicRng.new(seed)
      sides = 7
      rings = 3
      ring_pts = Array(Array(Garnet::Math::Vec3)).new(rings + 2)
      ring_splats = Array(Array(SplatWeights)).new(rings + 2)

      # Bottom pole
      ring_pts << [Garnet::Math::Vec3.new(center.x, center.y - ry * 0.85_f32, center.z)]
      ring_splats << [moss_splat]

      (1..rings).each do |ring|
        phi = (ring.to_f32 / (rings + 1).to_f32) * ::Math::PI.to_f32 - ::Math::PI.to_f32 * 0.5_f32
        cy = ::Math.sin(phi).to_f32
        cr = ::Math.cos(phi).to_f32
        pts = Array(Garnet::Math::Vec3).new(sides)
        splats = Array(SplatWeights).new(sides)
        sides.times do |side|
          theta = (side.to_f32 / sides.to_f32) * 2_f32 * ::Math::PI.to_f32
          jitter = rng.range(0.78_f32, 1.18_f32)
          px = center.x + ::Math.cos(theta).to_f32 * cr * rx * jitter
          py = center.y + cy * ry * rng.range(0.86_f32, 1.12_f32)
          pz = center.z + ::Math.sin(theta).to_f32 * cr * rz * jitter
          pts << Garnet::Math::Vec3.new(px, py, pz)
          moss_w = cy > 0.25_f32 ? 0.55_f32 : (cy < -0.15_f32 ? 0.45_f32 : 0.15_f32)
          splats << stone_splat.blend(moss_splat, moss_w)
        end
        ring_pts << pts
        ring_splats << splats
      end

      # Top pole
      ring_pts << [Garnet::Math::Vec3.new(center.x, center.y + ry * rng.range(0.82_f32, 1.05_f32), center.z)]
      ring_splats << [stone_splat.blend(moss_splat, 0.72_f32)]

      # Bottom cap
      bot = ring_pts[0][0]
      bot_c = ring_splats[0][0]
      sides.times do |side|
        nxt = (side + 1) % sides
        p1, p2 = ring_pts[1][side], ring_pts[1][nxt]
        c1, c2 = ring_splats[1][side], ring_splats[1][nxt]
        hint = ((p1 + p2 + bot) * (1_f32 / 3_f32)) - center
        add_tri(bot, p2, p1, {0_f32, 0_f32}, {0.5_f32, 0.5_f32}, {0_f32, 0.5_f32}, bot_c, c2, c1, hint, warp: false)
      end

      # Middle bands
      (1...rings).each do |ring|
        sides.times do |side|
          nxt = (side + 1) % sides
          a0, b0 = ring_pts[ring][side], ring_pts[ring][nxt]
          a1, b1 = ring_pts[ring + 1][side], ring_pts[ring + 1][nxt]
          ca0, cb0 = ring_splats[ring][side], ring_splats[ring][nxt]
          ca1, cb1 = ring_splats[ring + 1][side], ring_splats[ring + 1][nxt]
          hint = ((a0 + b0 + a1 + b1) * 0.25_f32) - center
          add_quad(
            a0, b0, b1, a1,
            {side.to_f32 * 0.35_f32, ring.to_f32 * 0.35_f32},
            {(side + 1).to_f32 * 0.35_f32, ring.to_f32 * 0.35_f32},
            {(side + 1).to_f32 * 0.35_f32, (ring + 1).to_f32 * 0.35_f32},
            {side.to_f32 * 0.35_f32, (ring + 1).to_f32 * 0.35_f32},
            ca0, cb0, cb1, ca1, hint, warp: false
          )
        end
      end

      # Top cap
      top = ring_pts[rings + 1][0]
      top_c = ring_splats[rings + 1][0]
      sides.times do |side|
        nxt = (side + 1) % sides
        p1, p2 = ring_pts[rings][side], ring_pts[rings][nxt]
        c1, c2 = ring_splats[rings][side], ring_splats[rings][nxt]
        hint = ((p1 + p2 + top) * (1_f32 / 3_f32)) - center
        add_tri(p1, p2, top, {0_f32, 0_f32}, {0.5_f32, 0_f32}, {0.25_f32, 0.5_f32}, c1, c2, top_c, hint, warp: false)
      end
    end

    # Ear-clipping triangulation of an arbitrary simple 2D polygon in the XZ plane
    # at elevation `y`, facing `+Y` when `upward == true` or `-Y` when `false`.
    def add_polygon_cap(
      points : Array(Vec2XZ),
      y : Float32,
      splat : SplatWeights,
      *,
      upward : Bool = true,
      uv_scale : Float32 = 1_f32,
      warp : Bool = false,
    ) : Nil
      return if points.size < 3
      poly = points.dup
      # Normalize winding to CCW in standard math (signed area > 0 in (x, z))
      if signed_area_xz(poly) < 0_f32
        poly.reverse!
      end
      n_vec = upward ? Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32) : Garnet::Math::Vec3.new(0_f32, -1_f32, 0_f32)
      idx_list = (0...poly.size).to_a

      guard = 0
      max_guard = poly.size * poly.size + 16
      while idx_list.size > 3 && guard < max_guard
        guard += 1
        ear = find_ear_index(poly, idx_list)
        break unless ear
        i_prev = idx_list[(ear - 1) % idx_list.size]
        i_curr = idx_list[ear]
        i_next = idx_list[(ear + 1) % idx_list.size]
        emit_cap_tri(poly[i_prev], poly[i_curr], poly[i_next], y, n_vec, splat, uv_scale, warp)
        idx_list.delete_at(ear)
      end

      if idx_list.size == 3
        emit_cap_tri(poly[idx_list[0]], poly[idx_list[1]], poly[idx_list[2]], y, n_vec, splat, uv_scale, warp)
      end
    end

    private def find_ear_index(poly : Array(Vec2XZ), idx_list : Array(Int32)) : Int32?
      idx_list.size.times do |pos|
        i_prev = idx_list[(pos - 1) % idx_list.size]
        i_curr = idx_list[pos]
        i_next = idx_list[(pos + 1) % idx_list.size]
        a = poly[i_prev]
        b = poly[i_curr]
        c = poly[i_next]
        next unless cross_xz(a, b, c) > 1e-6_f32
        next if any_point_in_tri?(poly, idx_list, i_prev, i_curr, i_next)
        return pos
      end
      nil
    end

    private def any_point_in_tri?(
      poly : Array(Vec2XZ),
      idx_list : Array(Int32),
      i_prev : Int32,
      i_curr : Int32,
      i_next : Int32,
    ) : Bool
      idx_list.any? do |candidate|
        candidate != i_prev && candidate != i_curr && candidate != i_next &&
          point_in_tri_xz?(poly[candidate], poly[i_prev], poly[i_curr], poly[i_next])
      end
    end

    def to_mesh3d? : Garnet::Graphics::Mesh3D?
      return nil if empty?
      Garnet::Graphics::Mesh3D.new(
        Garnet::Graphics::Stream(Float32).new(@positions),
        Garnet::Graphics::Stream(UInt32).new(@indices),
        uvs: Garnet::Graphics::Stream(Float32).new(@uvs),
        normals: Garnet::Graphics::Stream(Float32).new(@normals),
        colors: Garnet::Graphics::Stream(Float32).new(@colors)
      )
    end

    private def emit_cap_tri(
      a : Vec2XZ,
      b : Vec2XZ,
      c : Vec2XZ,
      y : Float32,
      hint : Garnet::Math::Vec3,
      splat : SplatWeights,
      uv_scale : Float32,
      warp : Bool,
    ) : Nil
      add_tri(
        Garnet::Math::Vec3.new(a.x, y, a.z),
        Garnet::Math::Vec3.new(b.x, y, b.z),
        Garnet::Math::Vec3.new(c.x, y, c.z),
        {a.x * uv_scale, a.z * uv_scale},
        {b.x * uv_scale, b.z * uv_scale},
        {c.x * uv_scale, c.z * uv_scale},
        splat, splat, splat,
        hint,
        warp: warp
      )
    end

    private def apply_warp(p : Garnet::Math::Vec3) : Garnet::Math::Vec3
      s = (@seed % 997_u64).to_f32 * 0.13_f32
      dx = ::Math.sin((p.y * 1.37_f32 + p.z * 0.71_f32 + s).to_f64).to_f32 * @organic_warp
      dz = ::Math.cos((p.y * 1.19_f32 + p.x * 0.83_f32 + s).to_f64).to_f32 * @organic_warp
      dy = ::Math.sin((p.x * 0.67_f32 + p.z * 0.79_f32 + s).to_f64).to_f32 * (@organic_warp * 0.45_f32)
      Garnet::Math::Vec3.new(p.x + dx, p.y + dy, p.z + dz)
    end

    private def signed_area_xz(poly : Array(Vec2XZ)) : Float32
      area = 0_f32
      poly.size.times do |i|
        a = poly[i]
        b = poly[(i + 1) % poly.size]
        area += (a.x * b.z - b.x * a.z)
      end
      area * 0.5_f32
    end

    private def cross_xz(a : Vec2XZ, b : Vec2XZ, c : Vec2XZ) : Float32
      (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x)
    end

    private def point_in_tri_xz?(p : Vec2XZ, a : Vec2XZ, b : Vec2XZ, c : Vec2XZ) : Bool
      c1 = cross_xz(a, b, p)
      c2 = cross_xz(b, c, p)
      c3 = cross_xz(c, a, p)
      c1 >= -1e-5_f32 && c2 >= -1e-5_f32 && c3 >= -1e-5_f32
    end
  end
end
