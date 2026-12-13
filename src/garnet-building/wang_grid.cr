module Garnet::Building
  # 2D grid & Wang-corner dual-grid boundary solver for a single building story.
  #
  # Evaluates 4-corner `(NW, NE, SE, SW)` occupancy bitmasks (`0..15`), traces
  # closed oriented exterior boundary loops (outward normal = `(dz, -dx)`), merges
  # straight collinear runs, and refines convex corners into 45° chamfers or
  # multi-segment smooth curved arcs based on each cell's `CornerStyle`.
  class WangGrid
    getter width : Int32
    getter depth : Int32
    getter cell_size : Float32
    getter story : Int32
    getter cells : Array(Array(GridCell))

    def initialize(
      @width : Int32,
      @depth : Int32,
      @cell_size : Float32,
      @story : Int32,
      @cells : Array(Array(GridCell)),
    )
    end

    # Parses a `StorySpec`'s compact grid rows into a `WangGrid`.
    def self.from_story(
      spec : StorySpec,
      story_index : Int32,
      cell_size : Float32,
      default_wall_splat : SplatWeights,
      default_roof_splat : SplatWeights,
      default_floor_splat : SplatWeights,
    ) : self
      w_splat = spec.wall_splat ? SplatWeights.from_array(spec.wall_splat) : default_wall_splat
      r_splat = spec.roof_splat ? SplatWeights.from_array(spec.roof_splat) : default_roof_splat
      f_splat = spec.floor_splat ? SplatWeights.from_array(spec.floor_splat) : default_floor_splat

      depth = spec.depth
      width = spec.width
      cells = Array.new(depth) do |row_z|
        row = spec.rows[row_z]? || ""
        Array.new(width) do |col_x|
          ch = col_x < row.size ? row[col_x] : '.'
          kind, style = parse_cell_char(ch)
          GridCell.new(kind, style, w_splat, r_splat, f_splat)
        end
      end

      new(width, depth, cell_size, story_index, cells)
    end

    def self.parse_cell_char(ch : Char) : {CellKind, CornerStyle}
      case ch
      when 'I', 'i', '#' then {CellKind::Interior, CornerStyle::Square}
      when 'C', 'c'      then {CellKind::Interior, CornerStyle::Chamfer}
      when 'R', 'r'      then {CellKind::Interior, CornerStyle::Curved}
      when 'P', 'p'      then {CellKind::Porch, CornerStyle::Square}
      when 'K', 'k'      then {CellKind::Porch, CornerStyle::Chamfer}
      when 'U', 'u'      then {CellKind::Porch, CornerStyle::Curved}
      when 'T', 't'      then {CellKind::Tower, CornerStyle::Curved}
      when 'S', 's'      then {CellKind::Tower, CornerStyle::Square}
      else                    {CellKind::Empty, CornerStyle::Square}
      end
    end

    def cell(x : Int32, z : Int32) : GridCell
      return GridCell.new if x < 0 || z < 0 || x >= @width || z >= @depth
      @cells[z][x]
    end

    # Local XZ position of grid vertex `(gx, gz)` centered around the grid's origin.
    def grid_point(gx : Int32, gz : Int32) : Vec2XZ
      origin_x = -@width.to_f32 * @cell_size * 0.5_f32
      origin_z = -@depth.to_f32 * @cell_size * 0.5_f32
      Vec2XZ.new(origin_x + gx.to_f32 * @cell_size, origin_z + gz.to_f32 * @cell_size)
    end

    # Local XZ center of cell `(cx, cz)`.
    def cell_center(cx : Int32, cz : Int32) : Vec2XZ
      origin_x = -@width.to_f32 * @cell_size * 0.5_f32
      origin_z = -@depth.to_f32 * @cell_size * 0.5_f32
      Vec2XZ.new(origin_x + (cx.to_f32 + 0.5_f32) * @cell_size, origin_z + (cz.to_f32 + 0.5_f32) * @cell_size)
    end

    # Computes the 4-bit Wang-corner mask `(NW=1, NE=2, SE=4, SW=8)` at dual grid
    # corner `(vx, vz)` where `vx in 0..width`, `vz in 0..depth`.
    def wang_mask(vx : Int32, vz : Int32, & : GridCell -> Bool) : UInt8
      mask = 0_u8
      mask |= 1_u8 if yield(cell(vx - 1, vz - 1)) # NW
      mask |= 2_u8 if yield(cell(vx, vz - 1))     # NE
      mask |= 4_u8 if yield(cell(vx, vz))         # SE
      mask |= 8_u8 if yield(cell(vx - 1, vz))     # SW
      mask
    end

    # Extracts closed oriented boundary loops for all cells matching `&predicate`,
    # with convex corners refined according to cell `CornerStyle`.
    def extract_loops(edge_kind : EdgeKind, & : GridCell -> Bool) : Array(BoundaryLoop)
      raw_edges = [] of RawGridEdge
      @depth.times do |row_z|
        @width.times do |col_x|
          current = cell(col_x, row_z)
          next unless yield(current)

          # North edge (x, z) -> (x + 1, z), outward = (0, -1)
          unless yield(cell(col_x, row_z - 1))
            raw_edges << RawGridEdge.new({col_x, row_z}, {col_x + 1, row_z}, current)
          end
          # East edge (x + 1, z) -> (x + 1, z + 1), outward = (+1, 0)
          unless yield(cell(col_x + 1, row_z))
            raw_edges << RawGridEdge.new({col_x + 1, row_z}, {col_x + 1, row_z + 1}, current)
          end
          # South edge (x + 1, z + 1) -> (x, z + 1), outward = (0, +1)
          unless yield(cell(col_x, row_z + 1))
            raw_edges << RawGridEdge.new({col_x + 1, row_z + 1}, {col_x, row_z + 1}, current)
          end
          # West edge (x, z + 1) -> (x, z), outward = (-1, 0)
          unless yield(cell(col_x - 1, row_z))
            raw_edges << RawGridEdge.new({col_x, row_z + 1}, {col_x, row_z}, current)
          end
        end
      end

      return [] of BoundaryLoop if raw_edges.empty?

      stitch_loops(raw_edges, edge_kind)
    end

    private def stitch_loops(raw_edges : Array(RawGridEdge), edge_kind : EdgeKind) : Array(BoundaryLoop)
      by_start = Hash({Int32, Int32}, Array(Int32)).new
      raw_edges.each_with_index do |edge, idx|
        (by_start[edge.a] ||= [] of Int32) << idx
      end
      used = Array(Bool).new(raw_edges.size, false)
      loops = [] of BoundaryLoop

      raw_edges.size.times do |start_idx|
        next if used[start_idx]
        chain = [] of RawGridEdge
        curr_idx = start_idx
        loop do
          used[curr_idx] = true
          edge = raw_edges[curr_idx]
          chain << edge
          next_candidates = by_start[edge.b]?
          break unless next_candidates
          picked : Int32? = nil
          next_candidates.each do |cand|
            next if used[cand]
            # Prefer turning right (convex exterior turn) if vertex has degree 4 (checkerboard pinch)
            if picked.nil?
              picked = cand
            else
              d_prev = Vec2XZ.new((edge.b[0] - edge.a[0]).to_f32, (edge.b[1] - edge.a[1]).to_f32)
              cand_e = raw_edges[cand]
              d_cand = Vec2XZ.new((cand_e.b[0] - cand_e.a[0]).to_f32, (cand_e.b[1] - cand_e.a[1]).to_f32)
              picked = cand if d_prev.cross(d_cand) > 0_f32
            end
          end
          break unless picked
          curr_idx = picked
          break if raw_edges[curr_idx].a == chain.first.a && chain.size > 2
        end
        next if chain.size < 3
        loops << refine_loop(chain, edge_kind)
      end

      loops
    end

    # Offsets a closed 2D polygon outward by `distance` (positive = expand, negative = inset)
    # using clean miter joins clamped to avoid spikes on acute corners.
    def self.offset_polygon(points : Array(Vec2XZ), distance : Float32) : Array(Vec2XZ)
      n = points.size
      return points.dup if n < 3 || distance.abs < 1e-5_f32
      result = Array(Vec2XZ).new(n)
      n.times do |i|
        p_prev = points[(i - 1) % n]
        p_curr = points[i]
        p_next = points[(i + 1) % n]

        e0 = (p_curr - p_prev).normalized
        e1 = (p_next - p_curr).normalized
        n0 = Vec2XZ.new(e0.z, -e0.x)
        n1 = Vec2XZ.new(e1.z, -e1.x)

        bisector = n0 + n1
        blen = bisector.length
        if blen < 1e-4_f32
          result << (p_curr + n0 * distance)
        else
          dir = bisector * (1_f32 / blen)
          denom = ::Math.max(0.45_f32, dir.dot(n0))
          miter_len = (distance / denom).clamp(-distance.abs * 2.2_f32, distance.abs * 2.2_f32)
          result << (p_curr + dir * miter_len)
        end
      end
      result
    end

    private record RawGridEdge, a : {Int32, Int32}, b : {Int32, Int32}, cell : GridCell

    private record LoopVertex, point : Vec2XZ, style : CornerStyle, splat : SplatWeights, curved : Bool

    private def refine_loop(chain : Array(RawGridEdge), edge_kind : EdgeKind) : BoundaryLoop
      raw_verts = [] of LoopVertex
      chain.size.times do |idx|
        prev_e = chain[(idx - 1) % chain.size]
        curr_e = chain[idx]
        append_refined_corner(raw_verts, prev_e, curr_e)
      end

      clean = deduplicate_vertices(raw_verts)
      raw_segs = Array(BoundaryEdge).new(clean.size)
      clean.size.times do |idx|
        vert_a = clean[idx]
        vert_b = clean[(idx + 1) % clean.size]
        next if vert_a.point.distance(vert_b.point) < 1e-3_f32
        dir = (vert_b.point - vert_a.point).normalized
        out_n = Vec2XZ.new(dir.z, -dir.x)
        raw_segs << BoundaryEdge.new(
          vert_a.point, vert_b.point, out_n, edge_kind, @story, vert_a.splat, vert_a.style, vert_a.curved
        )
      end

      BoundaryLoop.new(merge_collinear_edges(raw_segs), @story, edge_kind)
    end

    private def append_refined_corner(
      verts : Array(LoopVertex),
      prev_e : RawGridEdge,
      curr_e : RawGridEdge,
    ) : Nil
      corner_pt = grid_point(curr_e.a[0], curr_e.a[1])
      d_in = Vec2XZ.new((prev_e.b[0] - prev_e.a[0]).to_f32, (prev_e.b[1] - prev_e.a[1]).to_f32).normalized
      d_out = Vec2XZ.new((curr_e.b[0] - curr_e.a[0]).to_f32, (curr_e.b[1] - curr_e.a[1]).to_f32).normalized
      style = curr_e.cell.corner_style
      splat = curr_e.cell.wall_splat

      if d_in.cross(d_out) <= 0.5_f32 || style.square?
        verts << LoopVertex.new(corner_pt, style, splat, false)
        return
      end

      if style.chamfer?
        bevel = @cell_size * 0.36_f32
        verts << LoopVertex.new(corner_pt - d_in * bevel, CornerStyle::Chamfer, splat, false)
        verts << LoopVertex.new(corner_pt + d_out * bevel, style, splat, false)
      else
        append_curved_corner(verts, corner_pt, d_in, d_out, splat)
      end
    end

    private def append_curved_corner(
      verts : Array(LoopVertex),
      corner_pt : Vec2XZ,
      d_in : Vec2XZ,
      d_out : Vec2XZ,
      splat : SplatWeights,
    ) : Nil
      radius = @cell_size * 0.46_f32
      p_start = corner_pt - d_in * radius
      p_end = corner_pt + d_out * radius
      arc_center = p_start + d_out * radius
      a_start = ::Math.atan2((p_start.z - arc_center.z).to_f64, (p_start.x - arc_center.x).to_f64)
      a_end = ::Math.atan2((p_end.z - arc_center.z).to_f64, (p_end.x - arc_center.x).to_f64)
      delta = a_end - a_start
      delta += 2.0 * ::Math::PI if delta < -::Math::PI
      delta -= 2.0 * ::Math::PI if delta > ::Math::PI

      arc_segs = 3
      (0..arc_segs).each do |step|
        ang = a_start + delta * (step.to_f64 / arc_segs.to_f64)
        arc_p = Vec2XZ.new(
          arc_center.x + (::Math.cos(ang) * radius).to_f32,
          arc_center.z + (::Math.sin(ang) * radius).to_f32
        )
        verts << LoopVertex.new(arc_p, CornerStyle::Curved, splat, step < arc_segs)
      end
    end

    private def deduplicate_vertices(verts : Array(LoopVertex)) : Array(LoopVertex)
      clean = [] of LoopVertex
      verts.each do |vert|
        if prev = clean.last?
          next if prev.point.distance(vert.point) < 1e-3_f32
        end
        clean << vert
      end
      if clean.size > 1 && clean.first.point.distance(clean.last.point) < 1e-3_f32
        clean.pop
      end
      clean
    end

    private def collinear_mergeable?(first : BoundaryEdge, second : BoundaryEdge) : Bool
      !first.curved? && !second.curved? &&
        first.normal.dot(second.normal) > 0.999_f32 &&
        first.kind == second.kind
    end

    private def merge_collinear_edges(edges : Array(BoundaryEdge)) : Array(BoundaryEdge)
      return edges if edges.size < 2
      merged = [] of BoundaryEdge
      edges.each do |edge|
        if (prev = merged.last?) && collinear_mergeable?(prev, edge)
          merged[-1] = BoundaryEdge.new(
            prev.start_pt, edge.end_pt, prev.normal, prev.kind, prev.story, prev.splat, prev.corner_style, false
          )
        else
          merged << edge
        end
      end
      if merged.size > 1 && collinear_mergeable?(merged.last, merged.first)
        first = merged.first
        last = merged.last
        merged[0] = BoundaryEdge.new(
          last.start_pt, first.end_pt, first.normal, first.kind, first.story, first.splat, first.corner_style, false
        )
        merged.pop
      end
      merged
    end
  end
end
