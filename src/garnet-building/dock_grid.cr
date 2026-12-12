require "json"
require "garnet-math"
require "./blueprint"

module Garnet::Building
  # Structural kind of a cell in a dynamically auto-tiled 3D dock grid.
  enum DockCellKind
    Empty
    Deck        # Standard timber pier deck; upgrades to plaza tile when surrounded on all 4 sides
    Bollard     # Mooring deck cell; open edges receive brass-capped mooring bollards & rope cleats
    Railed      # Railed deck cell; open edges receive safety timber railings
    Lantern     # Lantern deck cell; places a dock lantern post on an outer corner or open edge
    StairsAuto  # Beach/shore stairs automatically oriented away from the connected dock
    StairsNorth # Stairs descending toward -Z (North)
    StairsEast  # Stairs descending toward +X (East)
    StairsSouth # Stairs descending toward +Z (South)
    StairsWest  # Stairs descending toward -X (West)

    def occupied? : Bool
      !empty?
    end

    def stairs? : Bool
      stairs_auto? || stairs_north? || stairs_east? || stairs_south? || stairs_west?
    end

    def explicit_stair_facing : Facing?
      case self
      when StairsNorth then Facing::North
      when StairsEast  then Facing::East
      when StairsSouth then Facing::South
      when StairsWest  then Facing::West
      else                  nil
      end
    end

    def self.from_char(ch : Char) : self
      case ch
      when '#', 'D' then Deck
      when 'B'      then Bollard
      when 'R'      then Railed
      when 'L'      then Lantern
      when 'S'      then StairsAuto
      when '^'      then StairsNorth
      when '>'      then StairsEast
      when 'v', 'V' then StairsSouth
      when '<'      then StairsWest
      else               Empty
      end
    end
  end

  # Suppresses edge curbs and adjacent corner posts along a specific dock cell edge
  # (for example, where a tiled dock meets a boathouse entrance seamlessly).
  struct DockOpenEdge
    include JSON::Serializable

    getter gx : Int32
    getter gz : Int32
    getter side : String

    def initialize(@gx : Int32, @gz : Int32, @side : String)
    end
  end

  # Reusable modular GLB tileset for a 3D dock network.
  #
  # Piece orientation convention (glTF right-handed Y-up, tile centered at local X=0, Z=0, deck top at Y=0):
  # - `deck` / `plaza`: `tile_size × tile_size` horizontal plank deck (planks aligned across E-W travel at yaw 0).
  # - `edge_*`: `tile_size` wide border placed along the `+Z` (`Facing::South`) edge of the tile.
  # - `corner_*`: post/lantern placed at the `(+tile_size/2, 0, +tile_size/2)` (South-East) corner at yaw 0.
  # - `stairs`: `tile_size` wide stair ramp starting at `-Z` (`y = 0`) and descending toward `+Z` (`Facing::South`, `y = -stair_drop`).
  struct DockPalette
    include JSON::Serializable

    getter deck : String
    getter plaza : String? = nil
    getter edge_curb : String? = nil
    getter edge_bollard : String? = nil
    getter edge_railing : String? = nil
    getter corner_post : String? = nil
    getter corner_lantern : String? = nil
    getter stairs : String? = nil

    def initialize(
      @deck : String,
      @plaza : String? = nil,
      @edge_curb : String? = nil,
      @edge_bollard : String? = nil,
      @edge_railing : String? = nil,
      @corner_post : String? = nil,
      @corner_lantern : String? = nil,
      @stairs : String? = nil,
    )
    end
  end

  # Authored 3D dock grid document (`.dock.json`).
  struct DockDocument
    include JSON::Serializable

    CONTRACT_VERSION = "garnet-dock-v1"

    getter version : String = CONTRACT_VERSION
    getter id : String = "dock"
    getter tile_size : Float32 = 4.0_f32
    getter deck_elevation : Float32 = 0.0_f32
    getter stair_drop : Float32 = 0.95_f32
    getter origin_x : Float32 = 0.0_f32
    getter origin_z : Float32 = 0.0_f32
    getter rows : Array(String) = [] of String
    getter palette : DockPalette
    getter open_edges : Array(DockOpenEdge) = [] of DockOpenEdge

    def initialize(
      @id : String,
      @palette : DockPalette,
      @rows : Array(String) = [] of String,
      tile_size : Number = 4.0_f32,
      deck_elevation : Number = 0.0_f32,
      stair_drop : Number = 0.95_f32,
      origin_x : Number = 0.0_f32,
      origin_z : Number = 0.0_f32,
      @open_edges : Array(DockOpenEdge) = [] of DockOpenEdge,
      @version : String = CONTRACT_VERSION,
    )
      @tile_size = tile_size.to_f32
      @deck_elevation = deck_elevation.to_f32
      @stair_drop = stair_drop.to_f32
      @origin_x = origin_x.to_f32
      @origin_z = origin_z.to_f32
    end
  end

  # Merged walkable deck or sloped stair surface in dock-local space.
  struct DockWalkSurface
    getter x : Float32
    getter y : Float32
    getter z : Float32
    getter width : Float32
    getter depth : Float32
    getter yaw_deg : Float32
    getter slope_z : Float32
    getter? stairs : Bool

    def initialize(
      x : Number, y : Number, z : Number,
      width : Number, depth : Number,
      yaw_deg : Number = 0_f32,
      slope_z : Number = 0_f32,
      @stairs : Bool = false,
    )
      @x = x.to_f32
      @y = y.to_f32
      @z = z.to_f32
      @width = width.to_f32
      @depth = depth.to_f32
      @yaw_deg = yaw_deg.to_f32
      @slope_z = slope_z.to_f32
    end
  end

  # Solid railing barrier segment along a railed outer edge in dock-local space.
  struct DockEdgeBarrier
    getter x : Float32
    getter y : Float32
    getter z : Float32
    getter half_x : Float32
    getter half_z : Float32
    getter height : Float32

    def initialize(x : Number, y : Number, z : Number, half_x : Number, half_z : Number, height : Number = 1.2_f32)
      @x = x.to_f32
      @y = y.to_f32
      @z = z.to_f32
      @half_x = half_x.to_f32
      @half_z = half_z.to_f32
      @height = height.to_f32
    end
  end

  # Parsed 2D grid of dock cells with 4-way cardinal bitmask queries.
  class DockGrid
    BIT_N = 1_u8
    BIT_E = 2_u8
    BIT_S = 4_u8
    BIT_W = 8_u8

    getter width : Int32
    getter depth : Int32
    getter cells : Array(Array(DockCellKind))

    def initialize(@width : Int32, @depth : Int32, @cells : Array(Array(DockCellKind)))
    end

    def self.from_rows(rows : Array(String)) : self
      depth = rows.size
      width = rows.max_of?(&.size) || 0
      grid = Array(Array(DockCellKind)).new(depth) do |row|
        row_str = rows[row]
        Array(DockCellKind).new(width) do |col|
          col < row_str.size ? DockCellKind.from_char(row_str[col]) : DockCellKind::Empty
        end
      end
      new(width, depth, grid)
    end

    def cell(gx : Int32, gz : Int32) : DockCellKind
      return DockCellKind::Empty if gx < 0 || gz < 0 || gx >= @width || gz >= @depth
      @cells[gz][gx]
    end

    def occupied?(gx : Int32, gz : Int32) : Bool
      cell(gx, gz).occupied?
    end

    def deck_like?(gx : Int32, gz : Int32) : Bool
      kind = cell(gx, gz)
      kind.occupied? && !kind.stairs?
    end

    # 4-way cardinal connectivity mask (`BIT_N | BIT_E | BIT_S | BIT_W`) for any occupied neighbor.
    def neighbor_mask(gx : Int32, gz : Int32) : UInt8
      mask = 0_u8
      mask |= BIT_N if occupied?(gx, gz - 1)
      mask |= BIT_E if occupied?(gx + 1, gz)
      mask |= BIT_S if occupied?(gx, gz + 1)
      mask |= BIT_W if occupied?(gx - 1, gz)
      mask
    end

    # 4-way connectivity mask counting only deck neighbors (excluding stairs).
    def deck_neighbor_mask(gx : Int32, gz : Int32) : UInt8
      mask = 0_u8
      mask |= BIT_N if deck_like?(gx, gz - 1)
      mask |= BIT_E if deck_like?(gx + 1, gz)
      mask |= BIT_S if deck_like?(gx, gz + 1)
      mask |= BIT_W if deck_like?(gx - 1, gz)
      mask
    end
  end

  # Deterministic 3D auto-tiling solver converting a `DockDocument` into a standard
  # `garnet-building-v1` `Blueprint` plus merged walkable deck/stair surfaces.
  module DockSolver
    TILE_DECK           = "dock_deck"
    TILE_PLAZA          = "dock_plaza"
    TILE_EDGE_CURB      = "dock_edge_curb"
    TILE_EDGE_BOLLARD   = "dock_edge_bollard"
    TILE_EDGE_RAILING   = "dock_edge_railing"
    TILE_CORNER_POST    = "dock_corner_post"
    TILE_CORNER_LANTERN = "dock_corner_lantern"
    TILE_STAIRS         = "dock_stairs"

    # Compiles *doc* into a `Blueprint` ready for `Garnet::Building.spawn`.
    def self.to_blueprint(doc : DockDocument) : Blueprint
      grid = DockGrid.from_rows(doc.rows)
      ts = doc.tile_size
      elev = doc.deck_elevation
      open_set = build_open_edge_set(doc.open_edges)

      builder = BlueprintBuilder.new(doc.id, tile_size: ts)
      register_palette(builder, doc.palette, ts)

      builder.floor(0, elev, 3.2_f32, name: "Dock_0", origin_x: doc.origin_x, origin_z: doc.origin_z) do |floor|
        grid.depth.times do |row|
          grid.width.times do |col|
            kind = grid.cell(col, row)
            next unless kind.occupied?
            place_cell(floor, grid, doc, open_set, col, row, kind)
          end
        end
      end

      builder.build
    end

    # Greedily merges contiguous deck cells into minimal axis-aligned `DockWalkSurface`
    # rectangles, plus one sloped `DockWalkSurface` ramp per stair cell.
    def self.walk_surfaces(doc : DockDocument) : Array(DockWalkSurface)
      grid = DockGrid.from_rows(doc.rows)
      surfaces = [] of DockWalkSurface
      merge_deck_walk_rects(grid, doc, surfaces)
      append_stair_walk_ramps(grid, doc, surfaces)
      surfaces
    end

    # Emits thin barrier segments along `Railed` outer dock edges so movers don't clip through railings.
    def self.railing_barriers(doc : DockDocument) : Array(DockEdgeBarrier)
      grid = DockGrid.from_rows(doc.rows)
      ts = doc.tile_size
      half = ts * 0.5_f32
      elev = doc.deck_elevation
      open_set = build_open_edge_set(doc.open_edges)
      barriers = [] of DockEdgeBarrier

      grid.depth.times do |row|
        grid.width.times do |col|
          next unless grid.cell(col, row).railed?
          cx = doc.origin_x + (col.to_f32 + 0.5_f32) * ts
          cz = doc.origin_z + (row.to_f32 + 0.5_f32) * ts
          open_cardinal_sides(grid, col, row, open_set).each do |side|
            barriers << edge_barrier(side, cx, elev, cz, half)
          end
        end
      end
      barriers
    end

    private def self.place_cell(
      floor : FloorBuilder,
      grid : DockGrid,
      doc : DockDocument,
      open_set : Set(Tuple(Int32, Int32, Facing)),
      col : Int32,
      row : Int32,
      kind : DockCellKind,
    ) : Nil
      ts = doc.tile_size
      elev = doc.deck_elevation
      cx = doc.origin_x + (col.to_f32 + 0.5_f32) * ts
      cz = doc.origin_z + (row.to_f32 + 0.5_f32) * ts

      if kind.stairs?
        facing = resolve_stair_facing(grid, col, row, kind)
        floor.cell(col, row, room_id: "dock_stairs", walkable: true, stairwell: true)
        if doc.palette.stairs
          floor.place("stairs_#{col}_#{row}", TILE_STAIRS, SegmentRole::DockStairs, cx, elev, cz, facing: facing, grid: [col, row])
        end
        return
      end

      floor.cell(col, row, room_id: "dock", walkable: true)
      place_deck_tile(floor, grid, doc.palette, col, row, cx, elev, cz)
      open_sides = open_cardinal_sides(grid, col, row, open_set)
      place_edge_tiles(floor, doc.palette, kind, col, row, cx, elev, cz, open_sides)
      place_corner_tiles(floor, grid, doc.palette, kind, col, row, cx, elev, cz, open_set, open_sides)
    end

    private def self.place_deck_tile(
      floor : FloorBuilder,
      grid : DockGrid,
      pal : DockPalette,
      col : Int32,
      row : Int32,
      cx : Float32,
      elev : Float32,
      cz : Float32,
    ) : Nil
      mask = grid.neighbor_mask(col, row)
      deck_mask = grid.deck_neighbor_mask(col, row)
      use_plaza = (deck_mask == 0x0F_u8) && !pal.plaza.nil?
      deck_tile_id = use_plaza ? TILE_PLAZA : TILE_DECK
      deck_yaw = compute_deck_yaw(mask, use_plaza)
      floor.place("deck_#{col}_#{row}", deck_tile_id, SegmentRole::DockDeck, cx, elev, cz, yaw_deg: deck_yaw, grid: [col, row])
    end

    private def self.place_edge_tiles(
      floor : FloorBuilder,
      pal : DockPalette,
      kind : DockCellKind,
      col : Int32,
      row : Int32,
      cx : Float32,
      elev : Float32,
      cz : Float32,
      open_sides : Array(Facing),
    ) : Nil
      edge_tile = edge_tile_for(kind, pal) || return
      open_sides.each do |side|
        floor.place("edge_#{col}_#{row}_#{side.to_s.downcase}", edge_tile, SegmentRole::DockEdge, cx, elev, cz, facing: side, grid: [col, row])
      end
    end

    private def self.place_corner_tiles(
      floor : FloorBuilder,
      grid : DockGrid,
      pal : DockPalette,
      kind : DockCellKind,
      col : Int32,
      row : Int32,
      cx : Float32,
      elev : Float32,
      cz : Float32,
      open_set : Set(Tuple(Int32, Int32, Facing)),
      open_sides : Array(Facing),
    ) : Nil
      placed_lantern = false
      convex_outer_corners(grid, col, row, open_set).each do |(corner_name, corner_yaw)|
        if kind.lantern? && !placed_lantern && pal.corner_lantern
          floor.place("lantern_#{col}_#{row}_#{corner_name}", TILE_CORNER_LANTERN, SegmentRole::DockCorner, cx, elev, cz, yaw_deg: corner_yaw, grid: [col, row])
          placed_lantern = true
        elsif pal.corner_post
          floor.place("corner_#{col}_#{row}_#{corner_name}", TILE_CORNER_POST, SegmentRole::DockCorner, cx, elev, cz, yaw_deg: corner_yaw, grid: [col, row])
        end
      end

      if kind.lantern? && !placed_lantern && pal.corner_lantern && !open_sides.empty?
        floor.place("lantern_#{col}_#{row}_edge", TILE_CORNER_LANTERN, SegmentRole::DockCorner, cx, elev, cz, yaw_deg: open_sides.first.yaw_deg, grid: [col, row])
      end
    end

    private def self.merge_deck_walk_rects(
      grid : DockGrid,
      doc : DockDocument,
      surfaces : Array(DockWalkSurface),
    ) : Nil
      ts = doc.tile_size
      elev = doc.deck_elevation
      visited = Array(Array(Bool)).new(grid.depth) { Array(Bool).new(grid.width, false) }

      grid.depth.times do |row|
        grid.width.times do |col|
          next if visited[row][col] || !grid.deck_like?(col, row)

          max_w = maximal_run_width(grid, visited, col, row)
          max_d = maximal_rect_depth(grid, visited, col, row, max_w)
          mark_visited(visited, col, row, max_w, max_d)

          w = max_w.to_f32 * ts
          d = max_d.to_f32 * ts
          cx = doc.origin_x + (col.to_f32 + max_w.to_f32 * 0.5_f32) * ts
          cz = doc.origin_z + (row.to_f32 + max_d.to_f32 * 0.5_f32) * ts
          surfaces << DockWalkSurface.new(cx, elev, cz, w + 0.16_f32, d + 0.16_f32)
        end
      end
    end

    private def self.maximal_run_width(grid : DockGrid, visited : Array(Array(Bool)), col : Int32, row : Int32) : Int32
      width = 0
      while col + width < grid.width && !visited[row][col + width] && grid.deck_like?(col + width, row)
        width += 1
      end
      width
    end

    private def self.maximal_rect_depth(grid : DockGrid, visited : Array(Array(Bool)), col : Int32, row : Int32, run_w : Int32) : Int32
      depth = 1
      while row + depth < grid.depth && row_available?(grid, visited, col, row + depth, run_w)
        depth += 1
      end
      depth
    end

    private def self.row_available?(grid : DockGrid, visited : Array(Array(Bool)), col : Int32, target_row : Int32, run_w : Int32) : Bool
      run_w.times do |off_x|
        return false if visited[target_row][col + off_x] || !grid.deck_like?(col + off_x, target_row)
      end
      true
    end

    private def self.mark_visited(visited : Array(Array(Bool)), col : Int32, row : Int32, run_w : Int32, run_d : Int32) : Nil
      run_d.times do |off_z|
        run_w.times do |off_x|
          visited[row + off_z][col + off_x] = true
        end
      end
    end

    private def self.append_stair_walk_ramps(
      grid : DockGrid,
      doc : DockDocument,
      surfaces : Array(DockWalkSurface),
    ) : Nil
      ts = doc.tile_size
      elev = doc.deck_elevation
      slope_z = -doc.stair_drop / {ts, 0.5_f32}.max
      mid_y = elev - doc.stair_drop * 0.5_f32

      grid.depth.times do |row|
        grid.width.times do |col|
          kind = grid.cell(col, row)
          next unless kind.stairs?
          facing = resolve_stair_facing(grid, col, row, kind)
          cx = doc.origin_x + (col.to_f32 + 0.5_f32) * ts
          cz = doc.origin_z + (row.to_f32 + 0.5_f32) * ts
          surfaces << DockWalkSurface.new(
            cx, mid_y, cz,
            width: ts,
            depth: ts + 0.35_f32,
            yaw_deg: facing.yaw_deg,
            slope_z: slope_z,
            stairs: true,
          )
        end
      end
    end

    private def self.edge_barrier(side : Facing, cx : Float32, elev : Float32, cz : Float32, half : Float32) : DockEdgeBarrier
      case side
      in Facing::North then DockEdgeBarrier.new(cx, elev + 0.6_f32, cz - half + 0.12_f32, half, 0.14_f32)
      in Facing::South then DockEdgeBarrier.new(cx, elev + 0.6_f32, cz + half - 0.12_f32, half, 0.14_f32)
      in Facing::East  then DockEdgeBarrier.new(cx + half - 0.12_f32, elev + 0.6_f32, cz, 0.14_f32, half)
      in Facing::West  then DockEdgeBarrier.new(cx - half + 0.12_f32, elev + 0.6_f32, cz, 0.14_f32, half)
      end
    end

    private def self.register_palette(builder : BlueprintBuilder, pal : DockPalette, ts : Float32) : Nil
      builder.tile(TILE_DECK, SegmentRole::DockDeck, pal.deck, width: ts, height: 3.4_f32, depth: ts, walkable: true)
      if glb = pal.plaza
        builder.tile(TILE_PLAZA, SegmentRole::DockDeck, glb, width: ts, height: 3.4_f32, depth: ts, walkable: true)
      end
      if glb = pal.edge_curb
        builder.tile(TILE_EDGE_CURB, SegmentRole::DockEdge, glb, width: ts, height: 0.4_f32, depth: 0.35_f32)
      end
      if glb = pal.edge_bollard
        builder.tile(TILE_EDGE_BOLLARD, SegmentRole::DockEdge, glb, width: ts, height: 1.0_f32, depth: 0.45_f32)
      end
      if glb = pal.edge_railing
        builder.tile(TILE_EDGE_RAILING, SegmentRole::DockEdge, glb, width: ts, height: 1.1_f32, depth: 0.35_f32)
      end
      if glb = pal.corner_post
        builder.tile(TILE_CORNER_POST, SegmentRole::DockCorner, glb, width: 0.45_f32, height: 1.2_f32, depth: 0.45_f32)
      end
      if glb = pal.corner_lantern
        builder.tile(TILE_CORNER_LANTERN, SegmentRole::DockCorner, glb, width: 0.65_f32, height: 2.8_f32, depth: 0.65_f32)
      end
      if glb = pal.stairs
        builder.tile(TILE_STAIRS, SegmentRole::DockStairs, glb, width: ts, height: 1.2_f32, depth: ts, walkable: true)
      end
    end

    private def self.build_open_edge_set(edges : Array(DockOpenEdge)) : Set(Tuple(Int32, Int32, Facing))
      set = Set(Tuple(Int32, Int32, Facing)).new
      edges.each do |edge|
        if facing = Facing.parse_side?(edge.side)
          set << {edge.gx, edge.gz, facing}
        end
      end
      set
    end

    private def self.side_open?(
      grid : DockGrid,
      gx : Int32,
      gz : Int32,
      side : Facing,
      open_set : Set(Tuple(Int32, Int32, Facing)),
    ) : Bool
      return false if open_set.includes?({gx, gz, side})
      case side
      in Facing::North then !grid.occupied?(gx, gz - 1)
      in Facing::East  then !grid.occupied?(gx + 1, gz)
      in Facing::South then !grid.occupied?(gx, gz + 1)
      in Facing::West  then !grid.occupied?(gx - 1, gz)
      end
    end

    private def self.open_cardinal_sides(
      grid : DockGrid,
      gx : Int32,
      gz : Int32,
      open_set : Set(Tuple(Int32, Int32, Facing)),
    ) : Array(Facing)
      sides = [] of Facing
      {Facing::North, Facing::East, Facing::South, Facing::West}.each do |side|
        sides << side if side_open?(grid, gx, gz, side, open_set)
      end
      sides
    end

    # Returns `{name, yaw_deg}` for each convex outer corner (two adjacent open edges).
    # Canonical corner piece sits at `(+half, 0, +half)` (South-East) at yaw 0:
    # - yaw   0° -> (+half, +half) SE
    # - yaw  90° -> (+half, -half) NE (glTF +Y CCW: (x, z) -> (z, -x))
    # - yaw 180° -> (-half, -half) NW
    # - yaw -90° -> (-half, +half) SW
    private def self.convex_outer_corners(
      grid : DockGrid,
      gx : Int32,
      gz : Int32,
      open_set : Set(Tuple(Int32, Int32, Facing)),
    ) : Array(Tuple(String, Float32))
      n_open = side_open?(grid, gx, gz, Facing::North, open_set)
      e_open = side_open?(grid, gx, gz, Facing::East, open_set)
      s_open = side_open?(grid, gx, gz, Facing::South, open_set)
      w_open = side_open?(grid, gx, gz, Facing::West, open_set)

      corners = [] of Tuple(String, Float32)
      corners << {"se", 0_f32} if s_open && e_open
      corners << {"ne", 90_f32} if n_open && e_open
      corners << {"nw", 180_f32} if n_open && w_open
      corners << {"sw", -90_f32} if s_open && w_open
      corners
    end

    private def self.compute_deck_yaw(mask : UInt8, plaza : Bool) : Float32
      return 0_f32 if plaza
      has_ns = (mask & (DockGrid::BIT_N | DockGrid::BIT_S)) != 0_u8
      has_ew = (mask & (DockGrid::BIT_E | DockGrid::BIT_W)) != 0_u8
      (has_ns && !has_ew) ? 90_f32 : 0_f32
    end

    private def self.edge_tile_for(kind : DockCellKind, pal : DockPalette) : String?
      case kind
      when DockCellKind::Railed  then pal.edge_railing ? TILE_EDGE_RAILING : (pal.edge_curb ? TILE_EDGE_CURB : nil)
      when DockCellKind::Bollard then pal.edge_bollard ? TILE_EDGE_BOLLARD : (pal.edge_curb ? TILE_EDGE_CURB : nil)
      else                            pal.edge_curb ? TILE_EDGE_CURB : nil
      end
    end

    # Resolves which direction a stair cell descends toward (away from its connected deck).
    private def self.resolve_stair_facing(grid : DockGrid, gx : Int32, gz : Int32, kind : DockCellKind) : Facing
      if explicit = kind.explicit_stair_facing
        return explicit
      end
      return Facing::North if grid.deck_like?(gx, gz + 1)
      return Facing::South if grid.deck_like?(gx, gz - 1)
      return Facing::West if grid.deck_like?(gx + 1, gz)
      return Facing::East if grid.deck_like?(gx - 1, gz)
      Facing::North
    end
  end
end
