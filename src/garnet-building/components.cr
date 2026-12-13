require "garnet-ecs"
require "garnet-math"
require "garnet-graphics"
require "./blueprint"

module Garnet::Building
  # How camera-facing occluding walls on the occupant's current floor are hidden.
  enum CutawayMode
    # Smoothly fades occluding walls out completely (or to `min_opacity`), BG3 / Diablo style.
    CompleteFade
    # Drops occluding walls to a low cutaway stub mesh/height so the room outline stays readable.
    Partial
  end

  # Runtime state of an animated hinged door leaf.
  enum DoorState
    Closed
    Opening
    Open
    Closing
  end

  module Components
    # Placed on the root building entity to configure cutaway behavior for every floor layer within.
    #
    # ```
    # building << Garnet::Building::Components::BuildingCutaway.new(
    #   wall_mode: Garnet::Building::CutawayMode::Partial,
    #   stub_height: 0.45_f32,
    #   fade_speed: 6.0_f32,
    # )
    # ```
    struct BuildingCutaway < Garnet::Component
      getter wall_mode : CutawayMode
      getter fade_speed : Float32
      getter min_opacity : Float32
      getter stub_height : Float32
      getter? hide_floors_above : Bool
      getter? hide_occluding_walls : Bool
      getter camera_normal_threshold : Float32
      getter? enabled : Bool

      def initialize(@wall_mode : CutawayMode = CutawayMode::CompleteFade,
                     fade_speed : Number = 6.0_f32,
                     min_opacity : Number = 0.0_f32,
                     stub_height : Number = 0.45_f32,
                     @hide_floors_above : Bool = true,
                     @hide_occluding_walls : Bool = true,
                     camera_normal_threshold : Number = 0.15_f32,
                     @enabled : Bool = true)
        @fade_speed = fade_speed.to_f32
        @min_opacity = min_opacity.to_f32.clamp(0_f32, 1_f32)
        @stub_height = stub_height.to_f32
        @camera_normal_threshold = camera_normal_threshold.to_f32
      end

      def with_wall_mode(mode : CutawayMode) : self
        self.class.new(mode,
          fade_speed: @fade_speed, min_opacity: @min_opacity, stub_height: @stub_height,
          hide_floors_above: @hide_floors_above, hide_occluding_walls: @hide_occluding_walls,
          camera_normal_threshold: @camera_normal_threshold, enabled: @enabled)
      end

      def with_min_opacity(opacity : Number) : self
        self.class.new(@wall_mode,
          fade_speed: @fade_speed, min_opacity: opacity, stub_height: @stub_height,
          hide_floors_above: @hide_floors_above, hide_occluding_walls: @hide_occluding_walls,
          camera_normal_threshold: @camera_normal_threshold, enabled: @enabled)
      end

      def with_enabled(flag : Bool) : self
        self.class.new(@wall_mode,
          fade_speed: @fade_speed, min_opacity: @min_opacity, stub_height: @stub_height,
          hide_floors_above: @hide_floors_above, hide_occluding_walls: @hide_occluding_walls,
          camera_normal_threshold: @camera_normal_threshold, enabled: flag)
      end
    end

    # Root component identifying a layered, tile-assembled building entity.
    struct Building < Garnet::Component
      getter blueprint : Blueprint
      getter active_floor : Int32?
      getter floor_entities : Array(Garnet::Entity)
      getter roof_entity : Garnet::Entity?
      getter door_entities : Hash(String, Garnet::Entity)
      getter? furnished : Bool

      def initialize(@blueprint : Blueprint,
                     @floor_entities : Array(Garnet::Entity) = [] of Garnet::Entity,
                     @roof_entity : Garnet::Entity? = nil,
                     @door_entities : Hash(String, Garnet::Entity) = {} of String => Garnet::Entity,
                     @active_floor : Int32? = nil,
                     @furnished : Bool = true)
      end

      def occupied? : Bool
        !@active_floor.nil?
      end

      def door?(id : String) : Garnet::Entity?
        @door_entities[id]?
      end

      def with_active_floor(floor : Int32?) : self
        self.class.new(@blueprint, @floor_entities, @roof_entity, @door_entities, floor, @furnished)
      end

      def with_furniture(present : Bool) : self
        self.class.new(@blueprint, @floor_entities, @roof_entity, @door_entities, @active_floor, present)
      end
    end

    # Child container entity for one story within a `Building`.
    struct FloorLayer < Garnet::Component
      getter building : Garnet::Entity
      getter floor_index : Int32
      getter elevation_y : Float32
      getter height : Float32
      getter current_opacity : Float32
      getter target_opacity : Float32

      def initialize(@building : Garnet::Entity, @floor_index : Int32,
                     elevation_y : Number, height : Number,
                     current_opacity : Number = 1_f32, target_opacity : Number = 1_f32)
        @elevation_y = elevation_y.to_f32
        @height = height.to_f32
        @current_opacity = current_opacity.to_f32
        @target_opacity = target_opacity.to_f32
      end

      def with_opacity(current_opacity : Float32, target_opacity : Float32) : self
        self.class.new(@building, @floor_index, @elevation_y, @height, current_opacity, target_opacity)
      end
    end

    # Child container entity for the building's roof layer.
    struct RoofLayer < Garnet::Component
      getter building : Garnet::Entity
      getter current_opacity : Float32
      getter target_opacity : Float32

      def initialize(@building : Garnet::Entity,
                     current_opacity : Number = 1_f32, target_opacity : Number = 1_f32)
        @current_opacity = current_opacity.to_f32
        @target_opacity = target_opacity.to_f32
      end

      def with_opacity(current_opacity : Float32, target_opacity : Float32) : self
        self.class.new(@building, current_opacity, target_opacity)
      end
    end

    # Individual tile/segment entity belonging to a building floor or roof layer.
    struct BuildingSegment < Garnet::Component
      getter building : Garnet::Entity
      getter floor_index : Int32
      getter role : SegmentRole
      getter outward_normal : Garnet::Math::Vec3?
      getter room_id : String?
      getter wall_height : Float32
      getter base_scale : Garnet::Math::Vec3
      getter full_draws : Array(Garnet::Graphics::Draw3D)
      getter stub_draws : Array(Garnet::Graphics::Draw3D)?
      getter current_opacity : Float32
      getter target_opacity : Float32
      getter? cutaway_active : Bool
      getter? using_stub : Bool
      getter? interior : Bool

      def initialize(@building : Garnet::Entity, @floor_index : Int32, @role : SegmentRole,
                     @full_draws : Array(Garnet::Graphics::Draw3D),
                     @stub_draws : Array(Garnet::Graphics::Draw3D)? = nil,
                     @outward_normal : Garnet::Math::Vec3? = nil,
                     @room_id : String? = nil,
                     wall_height : Number = 3.0_f32,
                     @base_scale : Garnet::Math::Vec3 = Garnet::Math::Vec3.one,
                     current_opacity : Number = 1_f32, target_opacity : Number = 1_f32,
                     @cutaway_active : Bool = false, @using_stub : Bool = false,
                     @interior : Bool = false)
        @wall_height = wall_height.to_f32
        @current_opacity = current_opacity.to_f32
        @target_opacity = target_opacity.to_f32
      end

      def with_state(*, current_opacity : Float32 = @current_opacity,
                     target_opacity : Float32 = @target_opacity,
                     cutaway_active : Bool = @cutaway_active,
                     using_stub : Bool = @using_stub) : self
        self.class.new(@building, @floor_index, @role, @full_draws, @stub_draws,
          outward_normal: @outward_normal, room_id: @room_id,
          wall_height: @wall_height, base_scale: @base_scale,
          current_opacity: current_opacity, target_opacity: target_opacity,
          cutaway_active: cutaway_active, using_stub: using_stub,
          interior: @interior)
      end
    end

    # Openable hinged door leaf entity pivoted at its jamb axis (local Y rotation).
    struct BuildingDoor < Garnet::Component
      getter building : Garnet::Entity
      getter door_id : String
      getter floor_index : Int32
      getter closed_yaw : Float32
      getter open_angle_rad : Float32
      getter current_angle : Float32
      getter target_angle : Float32
      getter speed_rad_per_sec : Float32
      getter state : DoorState
      getter? locked : Bool

      def initialize(@building : Garnet::Entity, @door_id : String, @floor_index : Int32,
                     closed_yaw : Number = 0_f32, open_angle_rad : Number = (::Math::PI * 0.52).to_f32,
                     speed_rad_per_sec : Number = 4.5_f32, @locked : Bool = false,
                     current_angle : Number = 0_f32, target_angle : Number = 0_f32,
                     @state : DoorState = DoorState::Closed)
        @closed_yaw = closed_yaw.to_f32
        @open_angle_rad = open_angle_rad.to_f32
        @speed_rad_per_sec = speed_rad_per_sec.to_f32
        @current_angle = current_angle.to_f32
        @target_angle = target_angle.to_f32
      end

      def open? : Bool
        @state.open? || @state.opening?
      end

      def open_fraction : Float32
        return 0_f32 if @open_angle_rad.abs < 1e-5_f32
        (@current_angle / @open_angle_rad).clamp(0_f32, 1_f32)
      end

      def with_motion(current_angle : Float32, target_angle : Float32, state : DoorState) : self
        self.class.new(@building, @door_id, @floor_index,
          closed_yaw: @closed_yaw, open_angle_rad: @open_angle_rad,
          speed_rad_per_sec: @speed_rad_per_sec, locked: @locked,
          current_angle: current_angle, target_angle: target_angle, state: state)
      end

      def with_locked(flag : Bool) : self
        self.class.new(@building, @door_id, @floor_index,
          closed_yaw: @closed_yaw, open_angle_rad: @open_angle_rad,
          speed_rad_per_sec: @speed_rad_per_sec, locked: flag,
          current_angle: @current_angle, target_angle: @target_angle, state: @state)
      end

      # Returns an updated copy commanded to open, or `nil` if locked.
      def opened? : self?
        return if @locked
        next_state = (@current_angle - @open_angle_rad).abs < 1e-4_f32 ? DoorState::Open : DoorState::Opening
        with_motion(@current_angle, @open_angle_rad, next_state)
      end

      # Returns an updated copy commanded to close.
      def closed : self
        next_state = @current_angle.abs < 1e-4_f32 ? DoorState::Closed : DoorState::Closing
        with_motion(@current_angle, 0_f32, next_state)
      end

      # Convenience helper to command a door entity open directly in the ECS world.
      def self.open!(entity : Garnet::Entity) : Bool
        door = entity[self]?
        return false unless door
        if nxt = door.opened?
          entity << nxt
          true
        else
          false
        end
      end

      # Convenience helper to command a door entity closed directly in the ECS world.
      def self.close!(entity : Garnet::Entity) : Bool
        door = entity[self]?
        return false unless door
        entity << door.closed
        true
      end

      # Convenience helper to toggle a door entity open/closed in the ECS world.
      def self.toggle!(entity : Garnet::Entity) : Bool
        door = entity[self]?
        return false unless door
        door.open? ? close!(entity) : open!(entity)
      end
    end

    # Tag placed on player / party character entities that trigger interior floor & wall cutaway.
    struct CutawayTarget < Garnet::Component
    end
  end
end
