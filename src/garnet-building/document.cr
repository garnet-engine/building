module Garnet::Building
  # Authored wall opening placed on a specific story & side (or auto-matched edge).
  class OpeningSpec
    include JSON::Serializable

    property story : Int32 = 0
    property side : String = "south"
    property along : Float32 = 0.5_f32
    property kind : OpeningKind = OpeningKind::Window
    property width : Float32 = 1.15_f32
    property height : Float32 = 1.35_f32
    property sill_height : Float32 = 0.88_f32
    property arch_segments : Int32 = 6
    property? awning : Bool = false
    property? lantern : Bool = false
    property prop_override : String? = nil

    def initialize(
      @story : Int32 = 0,
      @side : String = "south",
      @along : Float32 = 0.5_f32,
      @kind : OpeningKind = OpeningKind::Window,
      @width : Float32 = 1.15_f32,
      @height : Float32 = 1.35_f32,
      @sill_height : Float32 = 0.88_f32,
      @arch_segments : Int32 = 6,
      @awning : Bool = false,
      @lantern : Bool = false,
      @prop_override : String? = nil,
    )
    end
  end

  # Authored staircase connecting a building floor / porch deck to ground or an upper deck.
  class StairSpec
    include JSON::Serializable

    property x : Float32 = 0_f32
    property z : Float32 = 0_f32
    property facing : String = "south"
    property width : Float32 = 1.85_f32
    property from_story : Int32 = 0
    property target_y : Float32? = nil
    property style : StairStyle = StairStyle::Wooden
    property? use_prop : Bool = false

    def initialize(
      @x : Float32 = 0_f32,
      @z : Float32 = 0_f32,
      @facing : String = "south",
      @width : Float32 = 1.85_f32,
      @from_story : Int32 = 0,
      @target_y : Float32? = nil,
      @style : StairStyle = StairStyle::Wooden,
      @use_prop : Bool = false,
    )
    end

    def outward_dir : Vec2XZ
      case @facing.downcase
      when "north", "n" then Vec2XZ.new(0_f32, -1_f32)
      when "east", "e"  then Vec2XZ.new(1_f32, 0_f32)
      when "west", "w"  then Vec2XZ.new(-1_f32, 0_f32)
      else                   Vec2XZ.new(0_f32, 1_f32)
      end
    end
  end

  # Compact per-story 2D grid specification.
  #
  # Each character in `rows` encodes a cell's `CellKind` + `CornerStyle`:
  # - `.` or ` `: Empty
  # - `I`: Interior (Square corners)
  # - `C`: Interior (45° Chamfered outer corners)
  # - `R`: Interior (Smooth Curved outer corners)
  # - `P`: Porch / Veranda deck (Square corners)
  # - `K`: Porch / Veranda deck (Chamfered outer corners)
  # - `U`: Porch / Veranda deck (Curved outer corners)
  # - `T`: Tower (Curved round corners)
  # - `S`: Tower (Square corners)
  class StorySpec
    include JSON::Serializable

    property rows : Array(String) = [] of String
    property height : Float32? = nil
    property roof_style : RoofStyle? = nil
    property wall_splat : Array(Float32)? = nil
    property roof_splat : Array(Float32)? = nil
    property floor_splat : Array(Float32)? = nil

    def initialize(
      @rows : Array(String) = [] of String,
      @height : Float32? = nil,
      @roof_style : RoofStyle? = nil,
      @wall_splat : Array(Float32)? = nil,
      @roof_splat : Array(Float32)? = nil,
      @floor_splat : Array(Float32)? = nil,
    )
    end

    def depth : Int32
      @rows.size
    end

    def width : Int32
      @rows.max_of?(&.size) || 0
    end
  end

  # Authored dynamic building document (`.building.json`).
  class BuildingDocument
    include JSON::Serializable

    property name : String = "building"
    property theme : String = "default"
    property seed : UInt64 = 1_u64
    property base_elevation : Float32 = 0.0_f32
    property foundation : FoundationStyle = FoundationStyle::Auto
    property roof_style : RoofStyle? = nil
    property roof_pitch_deg : Float32? = nil
    property roof_flare : Float32? = nil
    property roof_ridge_axis : String = "auto"
    property? auto_openings : Bool = true
    property? porch_railings : Bool = true
    property? porch_awning : Bool = false
    property? porch_brow : Bool = false
    property? banners : Bool = false
    property? eave_lanterns : Bool = false
    property? gable_pediment : Bool = false
    property? porch_valance : Bool = false
    property? dyed_textiles : Bool = false
    property? shell_garland : Bool = false
    property? timber_framing : Bool = true
    property stories : Array(StorySpec) = [] of StorySpec
    property openings : Array(OpeningSpec) = [] of OpeningSpec
    property stairs : Array(StairSpec) = [] of StairSpec
    property wall_splat : Array(Float32) = [1_f32, 0_f32, 0_f32, 0_f32]
    property roof_splat : Array(Float32) = [1_f32, 0_f32, 0_f32, 0_f32]
    property floor_splat : Array(Float32) = [1_f32, 0_f32, 0_f32, 0_f32]
    property prop_overrides : Hash(String, String) = {} of String => String

    def initialize(
      @name : String = "building",
      @theme : String = "default",
      @seed : UInt64 = 1_u64,
      @base_elevation : Float32 = 0.0_f32,
      @foundation : FoundationStyle = FoundationStyle::Auto,
      @roof_style : RoofStyle? = nil,
      @roof_pitch_deg : Float32? = nil,
      @roof_flare : Float32? = nil,
      @roof_ridge_axis : String = "auto",
      @auto_openings : Bool = true,
      @porch_railings : Bool = true,
      @porch_awning : Bool = false,
      @porch_brow : Bool = false,
      @banners : Bool = false,
      @eave_lanterns : Bool = false,
      @gable_pediment : Bool = false,
      @porch_valance : Bool = false,
      @dyed_textiles : Bool = false,
      @shell_garland : Bool = false,
      @timber_framing : Bool = true,
      @stories : Array(StorySpec) = [] of StorySpec,
      @openings : Array(OpeningSpec) = [] of OpeningSpec,
      @stairs : Array(StairSpec) = [] of StairSpec,
      @wall_splat : Array(Float32) = [1_f32, 0_f32, 0_f32, 0_f32],
      @roof_splat : Array(Float32) = [1_f32, 0_f32, 0_f32, 0_f32],
      @floor_splat : Array(Float32) = [1_f32, 0_f32, 0_f32, 0_f32],
      @prop_overrides : Hash(String, String) = {} of String => String,
    )
    end
  end
end
