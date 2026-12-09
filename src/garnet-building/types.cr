module Garnet::Building
  # Structural role of a 2D cell inside a building story grid.
  enum CellKind
    Empty
    Interior
    Porch
    Tower
  end

  # Geometric corner treatment applied to convex outer corners of a cell during
  # Wang-corner dual-grid boundary refinement.
  enum CornerStyle
    Square
    Chamfer
    Curved
  end

  # Architectural wall aperture kind for planar 2D subdivision & extrusion.
  enum OpeningKind
    Door
    Window
    Archway
    BayWindow
    Shopfront
  end

  # Procedural roof profile generated over arbitrary Wang-corner footprints.
  enum RoofStyle
    Gable
    Hip
    TieredGable
    FlaredPacific
    CrossGableSaddle
    Conical
    FlatParapet
    Shed
  end

  # Substructure generated between ground floor and terrain / water surface.
  enum FoundationStyle
    Auto
    Plinth
    StoneBase
    BoulderBase
    WaterStilts
  end

  # Architectural style hint for generated staircases.
  enum StairStyle
    Wooden
    Stone
    Grand
  end

  # Classification of a 2D boundary edge emitted by the Wang-corner solver.
  enum EdgeKind
    ExteriorWall
    PorchEdge
    TowerWall
  end

  # Normalized 4-layer splat weights (`R, G, B, A`) matching `building_splat.slang`.
  struct SplatWeights
    getter r : Float32
    getter g : Float32
    getter b : Float32
    getter a : Float32

    def initialize(r : Number = 1_f32, g : Number = 0_f32, b : Number = 0_f32, a : Number = 0_f32)
      rf = ::Math.max(0_f32, r.to_f32)
      gf = ::Math.max(0_f32, g.to_f32)
      bf = ::Math.max(0_f32, b.to_f32)
      af = ::Math.max(0_f32, a.to_f32)
      sum = rf + gf + bf + af
      if sum > 1e-6_f32
        inv = 1_f32 / sum
        @r = rf * inv
        @g = gf * inv
        @b = bf * inv
        @a = af * inv
      else
        @r = 1_f32
        @g = 0_f32
        @b = 0_f32
        @a = 0_f32
      end
    end

    def self.from_array(values : Array(Float32)?) : self
      return new unless values && values.size >= 4
      new(values[0], values[1], values[2], values[3])
    end

    def blend(other : SplatWeights, factor : Float32) : self
      t = factor.clamp(0_f32, 1_f32)
      inv = 1_f32 - t
      SplatWeights.new(
        @r * inv + other.r * t,
        @g * inv + other.g * t,
        @b * inv + other.b * t,
        @a * inv + other.a * t
      )
    end

    LAYER0 = new(1_f32, 0_f32, 0_f32, 0_f32)
    LAYER1 = new(0_f32, 1_f32, 0_f32, 0_f32)
    LAYER2 = new(0_f32, 0_f32, 1_f32, 0_f32)
    LAYER3 = new(0_f32, 0_f32, 0_f32, 1_f32)
  end

  # A single cell inside a story's 2D grid.
  struct GridCell
    property kind : CellKind
    property corner_style : CornerStyle
    property wall_splat : SplatWeights
    property roof_splat : SplatWeights
    property floor_splat : SplatWeights

    def initialize(
      @kind : CellKind = CellKind::Empty,
      @corner_style : CornerStyle = CornerStyle::Square,
      @wall_splat : SplatWeights = SplatWeights::LAYER0,
      @roof_splat : SplatWeights = SplatWeights::LAYER0,
      @floor_splat : SplatWeights = SplatWeights::LAYER0,
    )
    end

    def occupied? : Bool
      !@kind.empty?
    end

    def enclosed? : Bool
      @kind.interior? || @kind.tower?
    end

    def porch? : Bool
      @kind.porch?
    end

    def tower? : Bool
      @kind.tower?
    end
  end

  # 2D point in building-local XZ plane (`x` east, `z` south).
  struct Vec2XZ
    getter x : Float32
    getter z : Float32

    def initialize(x : Number = 0_f32, z : Number = 0_f32)
      @x = x.to_f32
      @z = z.to_f32
    end

    def +(other : Vec2XZ) : Vec2XZ
      Vec2XZ.new(@x + other.x, @z + other.z)
    end

    def -(other : Vec2XZ) : Vec2XZ
      Vec2XZ.new(@x - other.x, @z - other.z)
    end

    def *(other : Number) : Vec2XZ
      scale = other.to_f32
      Vec2XZ.new(@x * scale, @z * scale)
    end

    def length : Float32
      ::Math.sqrt(@x * @x + @z * @z).to_f32
    end

    def normalized : Vec2XZ
      len = length
      return Vec2XZ.new(1_f32, 0_f32) if len < 1e-6_f32
      Vec2XZ.new(@x / len, @z / len)
    end

    def dot(other : Vec2XZ) : Float32
      @x * other.x + @z * other.z
    end

    def cross(other : Vec2XZ) : Float32
      @x * other.z - @z * other.x
    end

    def lerp(other : Vec2XZ, t : Float32) : Vec2XZ
      Vec2XZ.new(@x + (other.x - @x) * t, @z + (other.z - @z) * t)
    end

    def distance(other : Vec2XZ) : Float32
      (self - other).length
    end
  end

  # Oriented segment along a traced story boundary loop.
  # Outward normal points right of `start_pt -> end_pt` in XZ (CCW footprint in X-right, Z-down).
  struct BoundaryEdge
    getter start_pt : Vec2XZ
    getter end_pt : Vec2XZ
    getter normal : Vec2XZ
    getter kind : EdgeKind
    getter story : Int32
    getter splat : SplatWeights
    getter corner_style : CornerStyle
    getter? curved : Bool

    def initialize(
      @start_pt : Vec2XZ,
      @end_pt : Vec2XZ,
      @normal : Vec2XZ,
      @kind : EdgeKind,
      @story : Int32,
      @splat : SplatWeights = SplatWeights::LAYER0,
      @corner_style : CornerStyle = CornerStyle::Square,
      @curved : Bool = false,
    )
    end

    def length : Float32
      @start_pt.distance(@end_pt)
    end

    def midpoint : Vec2XZ
      @start_pt.lerp(@end_pt, 0.5_f32)
    end

    def tangent : Vec2XZ
      (@end_pt - @start_pt).normalized
    end

    def side_label : String
      if @normal.z.abs >= @normal.x.abs
        @normal.z >= 0_f32 ? "south" : "north"
      else
        @normal.x >= 0_f32 ? "east" : "west"
      end
    end
  end

  # Closed 2D polygon boundary loop extracted from a story's Wang-corner grid.
  class BoundaryLoop
    getter edges : Array(BoundaryEdge)
    getter story : Int32
    getter kind : EdgeKind

    def initialize(@edges : Array(BoundaryEdge), @story : Int32, @kind : EdgeKind)
    end

    def vertices : Array(Vec2XZ)
      @edges.map(&.start_pt)
    end

    def bounds_xz : {Float32, Float32, Float32, Float32}
      min_x = Float32::INFINITY
      max_x = -Float32::INFINITY
      min_z = Float32::INFINITY
      max_z = -Float32::INFINITY
      @edges.each do |edge|
        p = edge.start_pt
        min_x = p.x if p.x < min_x
        max_x = p.x if p.x > max_x
        min_z = p.z if p.z < min_z
        max_z = p.z if p.z > max_z
      end
      {min_x, max_x, min_z, max_z}
    end

    def centroid : Vec2XZ
      return Vec2XZ.new if @edges.empty?
      sx = 0_f32
      sz = 0_f32
      @edges.each do |edge|
        sx += edge.start_pt.x
        sz += edge.start_pt.z
      end
      inv = 1_f32 / @edges.size.to_f32
      Vec2XZ.new(sx * inv, sz * inv)
    end
  end

  # Exact architectural attachment point emitted by the building solver.
  # Micro-props snap their socket pivot (`back_center`, `bottom_center`, `top_center`)
  # onto `position`, facing along `normal` (+Z in prop-local space).
  struct PropSocket
    getter id : String
    getter tag : String
    getter position : Garnet::Math::Vec3
    getter normal : Garnet::Math::Vec3
    getter tangent : Garnet::Math::Vec3
    getter width : Float32
    getter height : Float32
    getter depth : Float32
    getter story : Int32
    getter preferred_asset : String?

    def initialize(
      @id : String,
      @tag : String,
      @position : Garnet::Math::Vec3,
      @normal : Garnet::Math::Vec3,
      @tangent : Garnet::Math::Vec3,
      @width : Float32 = 1_f32,
      @height : Float32 = 1_f32,
      @depth : Float32 = 0.5_f32,
      @story : Int32 = 0,
      @preferred_asset : String? = nil,
    )
    end

    # Yaw in radians aligning prop-local +Z to `normal`.
    def yaw : Float32
      ::Math.atan2(@normal.x.to_f64, @normal.z.to_f64).to_f32
    end
  end

  # Resolved micro-prop placement ready for instanced rendering.
  struct PropInstance
    getter asset : String
    getter position : Garnet::Math::Vec3
    getter rotation_y : Float32
    getter scale : Garnet::Math::Vec3
    getter transform : Garnet::Math::Mat4
    getter socket_id : String
    getter tag : String
    getter cull_distance : Float32
    getter? clamped : Bool

    def initialize(
      @asset : String,
      @position : Garnet::Math::Vec3,
      @rotation_y : Float32,
      @scale : Garnet::Math::Vec3,
      @socket_id : String,
      @tag : String,
      @cull_distance : Float32 = 90_f32,
      @clamped : Bool = false,
    )
      @transform = Garnet::Math::Mat4.translation(@position).rotate_y(@rotation_y).scale(@scale)
    end

    # Maximum non-uniform stretch ratio across the placed XY axes (`>= 1.0`).
    def xy_aspect_distortion : Float32
      ax = @scale.x.abs
      ay = @scale.y.abs
      lo = ::Math.min(ax, ay)
      return 1_f32 if lo <= 1e-6_f32
      (::Math.max(ax, ay) / lo).to_f32
    end
  end

  # Deterministic fast PRNG (SplitMix64) for variation across buildings and sockets.
  struct DeterministicRng
    @state : UInt64

    def initialize(seed : UInt64)
      @state = seed == 0_u64 ? 0x9e3779b97f4a7c15_u64 : seed
    end

    def next_u64 : UInt64
      @state &+= 0x9e3779b97f4a7c15_u64
      z = @state
      z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9_u64
      z = (z ^ (z >> 27)) &* 0x94d049bb133111eb_u64
      z ^ (z >> 31)
    end

    def next_float : Float32
      ((next_u64 >> 40).to_f32) / 16777216_f32
    end

    def range(min : Float32, max : Float32) : Float32
      min + (max - min) * next_float
    end
  end
end
