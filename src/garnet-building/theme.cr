module Garnet::Building
  # 4-layer 2x2 PBR splat atlas configuration for one building surface group
  # (wall, roof, or floor/deck).
  class SplatSurface
    include JSON::Serializable

    property albedo_atlas : String = ""
    property normal_height_atlas : String? = nil
    property orm_atlas : String? = nil
    property tile_scale : Float32 = 0.45_f32
    property height_blend : Float32 = 0.24_f32
    property normal_scale : Float32 = 0.95_f32
    property roughness : Float32 = 0.72_f32
    property specular_strength : Float32 = 0.45_f32
    property world_variation : Float32 = 0.08_f32
    property layer_names : Array(String) = ["primary", "secondary", "accent", "weather"]

    def initialize(
      @albedo_atlas : String = "",
      @normal_height_atlas : String? = nil,
      @orm_atlas : String? = nil,
      @tile_scale : Float32 = 0.45_f32,
      @height_blend : Float32 = 0.24_f32,
      @normal_scale : Float32 = 0.95_f32,
      @roughness : Float32 = 0.72_f32,
      @specular_strength : Float32 = 0.45_f32,
      @world_variation : Float32 = 0.08_f32,
      @layer_names : Array(String) = ["primary", "secondary", "accent", "weather"],
    )
    end
  end

  # Weighted rule binding a reusable ultra-HD micro-prop GLB to a socket tag.
  class PropRule
    include JSON::Serializable

    property asset : String
    property weight : Float32 = 1.0_f32
    property? fit_width : Bool = false
    property? fit_height : Bool = false
    property? uniform_scale : Bool = false
    property? tile_width : Bool = false
    property max_aspect_distortion : Float32 = 0.0_f32
    property min_scale : Float32 = 0.25_f32
    property max_scale : Float32 = 6.0_f32
    property nominal_width : Float32 = 1.0_f32
    property nominal_height : Float32 = 1.0_f32
    property nominal_depth : Float32 = 0.5_f32
    property offset : Array(Float32) = [0_f32, 0_f32, 0_f32]
    property rotation_offset_deg : Float32 = 0_f32
    property scale : Float32 = 1.0_f32
    property scale_jitter : Float32 = 0.0_f32
    property cull_distance : Float32 = 95_f32

    def initialize(
      @asset : String,
      @weight : Float32 = 1.0_f32,
      @fit_width : Bool = false,
      @fit_height : Bool = false,
      @uniform_scale : Bool = false,
      @tile_width : Bool = false,
      @max_aspect_distortion : Float32 = 0.0_f32,
      @min_scale : Float32 = 0.25_f32,
      @max_scale : Float32 = 6.0_f32,
      @nominal_width : Float32 = 1.0_f32,
      @nominal_height : Float32 = 1.0_f32,
      @nominal_depth : Float32 = 0.5_f32,
      @offset : Array(Float32) = [0_f32, 0_f32, 0_f32],
      @rotation_offset_deg : Float32 = 0_f32,
      @scale : Float32 = 1.0_f32,
      @scale_jitter : Float32 = 0.0_f32,
      @cull_distance : Float32 = 95_f32,
    )
    end
  end

  # Reusable architectural kit theme (`.btheme.json`) controlling structural
  # proportions, splat atlases, weathering bands, roof profiles, and socketed
  # micro-prop rules.
  class BuildingTheme
    include JSON::Serializable

    property name : String = "default"
    property cell_size : Float32 = 2.0_f32
    property story_height : Float32 = 2.85_f32
    property wall_thickness : Float32 = 0.30_f32
    property deck_thickness : Float32 = 0.24_f32
    property eave_overhang : Float32 = 0.85_f32
    property roof_pitch_deg : Float32 = 36_f32
    property roof_flare : Float32 = 0.35_f32
    property organic_warp : Float32 = 0.02_f32
    property base_weather_height : Float32 = 0.72_f32
    property eave_weather_band : Float32 = 0.42_f32
    property default_roof_style : RoofStyle = RoofStyle::FlaredPacific
    property default_foundation : FoundationStyle = FoundationStyle::Auto
    property wall_surface : SplatSurface = SplatSurface.new
    property roof_surface : SplatSurface = SplatSurface.new
    property floor_surface : SplatSurface = SplatSurface.new
    property props : Hash(String, Array(PropRule)) = {} of String => Array(PropRule)

    def initialize(
      @name : String = "default",
      @cell_size : Float32 = 2.0_f32,
      @story_height : Float32 = 2.85_f32,
      @wall_thickness : Float32 = 0.30_f32,
      @deck_thickness : Float32 = 0.24_f32,
      @eave_overhang : Float32 = 0.85_f32,
      @roof_pitch_deg : Float32 = 36_f32,
      @roof_flare : Float32 = 0.35_f32,
      @organic_warp : Float32 = 0.02_f32,
      @base_weather_height : Float32 = 0.72_f32,
      @eave_weather_band : Float32 = 0.42_f32,
      @default_roof_style : RoofStyle = RoofStyle::FlaredPacific,
      @default_foundation : FoundationStyle = FoundationStyle::Auto,
      @wall_surface : SplatSurface = SplatSurface.new,
      @roof_surface : SplatSurface = SplatSurface.new,
      @floor_surface : SplatSurface = SplatSurface.new,
      @props : Hash(String, Array(PropRule)) = {} of String => Array(PropRule),
    )
    end
  end
end
