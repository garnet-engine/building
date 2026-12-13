require "json"
require "garnet-math"

module Garnet::Building
  # Structural role of a modular tile or segment within a building or dock layer.
  enum SegmentRole
    FloorSlab
    Wall
    Corner
    DoorLeaf
    Stairs
    Roof
    Prop
    ExteriorTrim
    DockDeck
    DockEdge
    DockCorner
    DockStairs

    # True when this segment participates in camera-to-occupant wall cutaway on the active floor.
    def wall_cutaway_eligible? : Bool
      wall? || exterior_trim?
    end
  end

  # Cardinal wall/tile orientation in glTF right-handed Y-up space (+Z is canonical front).
  enum Facing
    South # +Z outward (canonical front, yaw 0)
    East  # +X outward (right, yaw +90 deg)
    North # -Z outward (back, yaw 180 deg)
    West  # -X outward (left, yaw -90 deg)

    def yaw_deg : Float32
      case self
      in South then 0_f32
      in East  then 90_f32
      in North then 180_f32
      in West  then -90_f32
      end
    end

    def outward_normal : Garnet::Math::Vec3
      case self
      in South then Garnet::Math::Vec3.new(0_f32, 0_f32, 1_f32)
      in East  then Garnet::Math::Vec3.new(1_f32, 0_f32, 0_f32)
      in North then Garnet::Math::Vec3.new(0_f32, 0_f32, -1_f32)
      in West  then Garnet::Math::Vec3.new(-1_f32, 0_f32, 0_f32)
      end
    end

    def facing_rad : Float32
      (yaw_deg * ::Math::PI / 180.0).to_f32
    end

    def opposite : Facing
      case self
      in South then North
      in North then South
      in East  then West
      in West  then East
      end
    end

    def self.parse_side?(side : String) : Facing?
      case side.downcase
      when "south", "s" then South
      when "east", "e"  then East
      when "north", "n" then North
      when "west", "w"  then West
      end
    end
  end

  # Axis-aligned 3D bounding box in building-local space (glTF Y-up).
  struct LocalBox
    include JSON::Serializable

    getter min : Array(Float32)
    getter max : Array(Float32)

    def initialize(@min : Array(Float32), @max : Array(Float32))
      unless @min.size == 3 && @max.size == 3
        raise ArgumentError.new("LocalBox requires 3-element min and max vectors")
      end
    end

    def self.new(min_x : Number, min_y : Number, min_z : Number,
                 max_x : Number, max_y : Number, max_z : Number) : self
      new([min_x.to_f32, min_y.to_f32, min_z.to_f32], [max_x.to_f32, max_y.to_f32, max_z.to_f32])
    end

    def contains_xz?(x : Float32, z : Float32) : Bool
      x >= @min[0] && x <= @max[0] && z >= @min[2] && z <= @max[2]
    end

    def contains?(pos : Garnet::Math::Vec3, y_margin : Float32 = 0_f32) : Bool
      contains_xz?(pos.x, pos.z) && pos.y >= (@min[1] - y_margin) && pos.y <= (@max[1] + y_margin)
    end
  end

  # One occupied grid cell in an arbitrarily shaped floor footprint (L-shape, courtyard, wings, tower).
  struct BlueprintCell
    include JSON::Serializable

    getter gx : Int32
    getter gy : Int32
    getter room_id : String?
    getter? walkable : Bool
    getter? stairwell : Bool

    def initialize(@gx : Int32, @gy : Int32, @room_id : String? = nil,
                   @walkable : Bool = true, @stairwell : Bool = false)
    end
  end

  # Hinge and swing metadata for an openable door leaf tile.
  struct DoorSpec
    include JSON::Serializable

    getter id : String
    getter hinge_offset : Array(Float32)
    getter open_angle_deg : Float32
    getter clear_width : Float32
    getter clear_height : Float32
    getter? swing_inward : Bool
    getter? locked : Bool

    def initialize(@id : String,
                   @hinge_offset : Array(Float32) = [0_f32, 0_f32, 0_f32],
                   open_angle_deg : Number = 95_f32,
                   clear_width : Number = 1.2_f32,
                   clear_height : Number = 2.2_f32,
                   @swing_inward : Bool = true,
                   @locked : Bool = false)
      @open_angle_deg = open_angle_deg.to_f32
      @clear_width = clear_width.to_f32
      @clear_height = clear_height.to_f32
    end
  end

  # Reusable modular tile entry in a building's tile palette.
  struct TileDefinition
    include JSON::Serializable

    getter id : String
    getter role : SegmentRole
    getter glb : String
    getter stub_glb : String?
    getter width : Float32
    getter height : Float32
    getter depth : Float32
    getter? walkable : Bool
    getter? pass_through : Bool

    def initialize(@id : String, @role : SegmentRole, @glb : String,
                   @stub_glb : String? = nil,
                   width : Number = 2.0_f32, height : Number = 3.0_f32, depth : Number = 0.34_f32,
                   @walkable : Bool = false, @pass_through : Bool = false)
      @width = width.to_f32
      @height = height.to_f32
      @depth = depth.to_f32
    end
  end

  # One placed tile instance within a floor or roof layer (building-local glTF Y-up coordinates).
  struct TilePlacement
    include JSON::Serializable

    getter id : String
    getter tile_id : String
    getter role : SegmentRole
    getter position : Array(Float32)
    getter yaw_deg : Float32
    getter scale : Array(Float32)
    getter outward_normal : Array(Float32)?
    getter room_id : String?
    getter grid : Array(Int32)?
    getter wall_height : Float32?
    getter? interior : Bool = false
    getter door : DoorSpec?
    getter open_spans : Array(Array(Float32))?

    def initialize(@id : String, @tile_id : String, @role : SegmentRole,
                   @position : Array(Float32) = [0_f32, 0_f32, 0_f32],
                   yaw_deg : Number = 0_f32,
                   @scale : Array(Float32) = [1_f32, 1_f32, 1_f32],
                   @outward_normal : Array(Float32)? = nil,
                   @room_id : String? = nil,
                   @grid : Array(Int32)? = nil,
                   wall_height : Number? = nil,
                   @interior : Bool = false,
                   @door : DoorSpec? = nil,
                   @open_spans : Array(Array(Float32))? = nil)
      @yaw_deg = yaw_deg.to_f32
      @wall_height = wall_height.try(&.to_f32)
    end

    def local_position : Garnet::Math::Vec3
      Garnet::Math::Vec3.new(@position[0], @position[1], @position[2])
    end

    # Optional dressing. Never postpone a door, staircase or structural
    # component, even when its placement is inside the building.
    def furniture? : Bool
      interior? && role.prop? && door.nil?
    end

    def local_scale : Garnet::Math::Vec3
      Garnet::Math::Vec3.new(@scale[0], @scale[1], @scale[2])
    end

    def local_normal : Garnet::Math::Vec3?
      if n = @outward_normal
        return unless n.size == 3
        v = Garnet::Math::Vec3.new(n[0], n[1], n[2])
        v.length > 1e-5_f32 ? v.normalized : nil
      end
    end
  end

  # One story of a variably-shaped building: arbitrary footprint cells/boxes + placed tiles.
  struct FloorPlan
    include JSON::Serializable

    getter index : Int32
    getter name : String
    getter elevation_y : Float32
    getter height : Float32
    getter cell_size : Float32
    getter origin_x : Float32
    getter origin_z : Float32
    getter cells : Array(BlueprintCell)
    getter interior_boxes : Array(LocalBox)
    getter tiles : Array(TilePlacement)

    def initialize(@index : Int32, @name : String,
                   elevation_y : Number, height : Number,
                   @cells : Array(BlueprintCell) = [] of BlueprintCell,
                   cell_size : Number = 2.0_f32,
                   origin_x : Number = 0_f32, origin_z : Number = 0_f32,
                   @interior_boxes : Array(LocalBox) = [] of LocalBox,
                   @tiles : Array(TilePlacement) = [] of TilePlacement)
      @elevation_y = elevation_y.to_f32
      @height = height.to_f32
      @cell_size = cell_size.to_f32
      @origin_x = origin_x.to_f32
      @origin_z = origin_z.to_f32
    end

    # Checks if local XZ lies inside this floor's footprint (supports arbitrary multi-cell shapes & wings).
    def contains_xz?(x : Float32, z : Float32) : Bool
      if @interior_boxes.any?(&.contains_xz?(x, z))
        return true
      end
      return false if @cells.empty? || @cell_size <= 0_f32
      gx = ((x - @origin_x) / @cell_size).floor.to_i
      gy = ((z - @origin_z) / @cell_size).floor.to_i
      @cells.any? { |cell| cell.gx == gx && cell.gy == gy }
    end

    # Checks if a building-local 3D point is standing inside this floor story.
    def contains_local?(pos : Garnet::Math::Vec3, y_margin : Float32 = 0.15_f32) : Bool
      return false unless pos.y >= (@elevation_y - y_margin) && pos.y < (@elevation_y + @height - y_margin)
      contains_xz?(pos.x, pos.z)
    end

    # Returns the room ID for local XZ, if tagged on a cell.
    def room_at(x : Float32, z : Float32) : String?
      return if @cells.empty? || @cell_size <= 0_f32
      gx = ((x - @origin_x) / @cell_size).floor.to_i
      gy = ((z - @origin_z) / @cell_size).floor.to_i
      @cells.find { |cell| cell.gx == gx && cell.gy == gy }.try(&.room_id)
    end
  end

  # Top roof cap layer (roof tiles, chimneys, dormers, rooftop pergolas).
  struct RoofPlan
    include JSON::Serializable

    getter name : String
    getter elevation_y : Float32
    getter tiles : Array(TilePlacement)

    def initialize(elevation_y : Number, @tiles : Array(TilePlacement) = [] of TilePlacement, @name : String = "Roof")
      @elevation_y = elevation_y.to_f32
    end
  end

  # Complete `garnet-building-v1` blueprint arranging tiles into floors and floors into a building.
  struct Blueprint
    include JSON::Serializable

    CONTRACT_VERSION = "garnet-building-v1"

    getter version : String
    getter id : String
    getter tile_size : Float32
    getter palette : Hash(String, TileDefinition)
    getter floors : Array(FloorPlan)
    getter roof : RoofPlan?

    def initialize(@id : String,
                   @palette : Hash(String, TileDefinition) = {} of String => TileDefinition,
                   @floors : Array(FloorPlan) = [] of FloorPlan,
                   @roof : RoofPlan? = nil,
                   tile_size : Number = 2.0_f32,
                   @version : String = CONTRACT_VERSION)
      @tile_size = tile_size.to_f32
    end

    # Finds the floor containing *local_pos*, or `nil` when outside all floor footprints.
    def floor_at(local_pos : Garnet::Math::Vec3, y_margin : Float32 = 0.15_f32) : FloorPlan?
      @floors.find(&.contains_local?(local_pos, y_margin))
    end

    # Enumerates all hinged doors across every floor.
    def each_door(& : Int32, TilePlacement, DoorSpec ->) : Nil
      @floors.each do |floor|
        floor.tiles.each do |tile|
          if spec = tile.door
            yield floor.index, tile, spec
          end
        end
      end
    end
  end

  # Fluent builder for arranging tiles into floors and floors into variably-shaped buildings.
  class BlueprintBuilder
    @palette = {} of String => TileDefinition
    @floors = [] of FloorPlan
    @roof : RoofPlan? = nil

    def initialize(@id : String, tile_size : Number = 2.0_f32)
      @tile_size = tile_size.to_f32
    end

    def tile(id : String, role : SegmentRole, glb : String, *,
             stub_glb : String? = nil, width : Number = @tile_size,
             height : Number = 3.0_f32, depth : Number = 0.34_f32,
             walkable : Bool = false, pass_through : Bool = false) : self
      @palette[id] = TileDefinition.new(id, role, glb, stub_glb: stub_glb,
        width: width, height: height, depth: depth, walkable: walkable, pass_through: pass_through)
      self
    end

    def floor(index : Int32, elevation_y : Number, height : Number, *,
              name : String = "Floor_#{index}",
              origin_x : Number = 0_f32, origin_z : Number = 0_f32,
              & : FloorBuilder ->) : self
      fb = FloorBuilder.new(index, name, elevation_y.to_f32, height.to_f32, @tile_size, origin_x.to_f32, origin_z.to_f32)
      yield fb
      @floors << fb.build
      self
    end

    def roof(elevation_y : Number, *, name : String = "Roof", & : RoofBuilder ->) : self
      rb = RoofBuilder.new(name, elevation_y.to_f32)
      yield rb
      @roof = rb.build
      self
    end

    def build : Blueprint
      Blueprint.new(@id, @palette.dup, @floors.dup, @roof, tile_size: @tile_size)
    end
  end

  class FloorBuilder
    @cells = [] of BlueprintCell
    @boxes = [] of LocalBox
    @tiles = [] of TilePlacement

    def initialize(@index : Int32, @name : String, @elevation_y : Float32,
                   @height : Float32, @cell_size : Float32,
                   @origin_x : Float32, @origin_z : Float32)
    end

    def cell(gx : Int32, gy : Int32, *, room_id : String? = nil, walkable : Bool = true, stairwell : Bool = false) : self
      @cells << BlueprintCell.new(gx, gy, room_id: room_id, walkable: walkable, stairwell: stairwell)
      self
    end

    def rect_cells(x_range : Range(Int32, Int32), y_range : Range(Int32, Int32), *, room_id : String? = nil) : self
      x_range.each do |grid_x|
        y_range.each do |grid_y|
          cell(grid_x, grid_y, room_id: room_id)
        end
      end
      self
    end

    def interior_box(min_x : Number, min_z : Number, max_x : Number, max_z : Number) : self
      @boxes << LocalBox.new(min_x, @elevation_y, min_z, max_x, @elevation_y + @height, max_z)
      self
    end

    def place(id : String, tile_id : String, role : SegmentRole,
              x : Number, y : Number, z : Number, *,
              facing : Facing? = nil, yaw_deg : Number? = nil,
              scale : Array(Float32) = [1_f32, 1_f32, 1_f32],
              outward_normal : Garnet::Math::Vec3? = nil,
              room_id : String? = nil, grid : Array(Int32)? = nil,
              wall_height : Number? = nil, interior : Bool = false,
              door : DoorSpec? = nil,
              open_spans : Array(Array(Float32))? = nil) : self
      final_yaw = yaw_deg ? yaw_deg.to_f32 : (facing ? facing.yaw_deg : 0_f32)
      norm = outward_normal || ((role.wall_cutaway_eligible? || role.door_leaf? || interior) ? facing.try(&.outward_normal) : nil)
      norm_arr = norm.try { |v| [v.x, v.y, v.z] }
      @tiles << TilePlacement.new(id, tile_id, role,
        position: [x.to_f32, y.to_f32, z.to_f32],
        yaw_deg: final_yaw, scale: scale,
        outward_normal: norm_arr, room_id: room_id, grid: grid,
        wall_height: wall_height || (role.wall? ? @height : nil),
        interior: interior, door: door, open_spans: open_spans)
      self
    end

    def build : FloorPlan
      FloorPlan.new(@index, @name, @elevation_y, @height,
        cells: @cells.dup, cell_size: @cell_size,
        origin_x: @origin_x, origin_z: @origin_z,
        interior_boxes: @boxes.dup, tiles: @tiles.dup)
    end
  end

  class RoofBuilder
    @tiles = [] of TilePlacement

    def initialize(@name : String, @elevation_y : Float32)
    end

    def place(id : String, tile_id : String, x : Number, y : Number, z : Number, *,
              yaw_deg : Number = 0_f32, scale : Array(Float32) = [1_f32, 1_f32, 1_f32]) : self
      @tiles << TilePlacement.new(id, tile_id, SegmentRole::Roof,
        position: [x.to_f32, y.to_f32, z.to_f32], yaw_deg: yaw_deg, scale: scale)
      self
    end

    def build : RoofPlan
      RoofPlan.new(@elevation_y, @tiles.dup, name: @name)
    end
  end
end
