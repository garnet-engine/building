module Garnet::Building
  # Measured local-space AABB of a GLB mesh in meters (`width, height, depth` + `min_y`).
  struct MeshBoundsMeters
    include JSON::Serializable

    getter width : Float32
    getter height : Float32
    getter depth : Float32
    getter min_y : Float32
    getter max_y : Float32

    def initialize(
      @width : Float32,
      @height : Float32,
      @depth : Float32,
      @min_y : Float32 = 0_f32,
      max_y : Float32? = nil,
    )
      @max_y = max_y || (@min_y + @height)
    end
  end

  # Concept-derived proportional sizing range for one architectural socket tag.
  class PartProportionRule
    include JSON::Serializable

    property width_ratio_min : Float32? = nil
    property width_ratio_max : Float32? = nil
    property height_ratio_min : Float32? = nil
    property height_ratio_max : Float32? = nil
    property door_height_ratio_min : Float32? = nil
    property door_height_ratio_max : Float32? = nil
    property max_aspect_distortion : Float32 = 1.25_f32
    property? aggregate_tiled_span : Bool = false
    property? allow_underwater : Bool = false

    def initialize(
      @width_ratio_min : Float32? = nil,
      @width_ratio_max : Float32? = nil,
      @height_ratio_min : Float32? = nil,
      @height_ratio_max : Float32? = nil,
      @door_height_ratio_min : Float32? = nil,
      @door_height_ratio_max : Float32? = nil,
      @max_aspect_distortion : Float32 = 1.25_f32,
      @aggregate_tiled_span : Bool = false,
      @allow_underwater : Bool = false,
    )
    end
  end

  # Concept-reference proportional sizing contract for one building archetype.
  class ConceptProportionSpec
    include JSON::Serializable

    property name : String
    property reference_concept : String = ""
    property building_aspect_wh_min : Float32 = 0.80_f32
    property building_aspect_wh_max : Float32 = 1.45_f32
    property max_aspect_distortion : Float32 = 1.25_f32
    property parts : Hash(String, PartProportionRule) = {} of String => PartProportionRule

    def initialize(
      @name : String,
      @reference_concept : String = "",
      @building_aspect_wh_min : Float32 = 0.80_f32,
      @building_aspect_wh_max : Float32 = 1.45_f32,
      @max_aspect_distortion : Float32 = 1.25_f32,
      @parts : Hash(String, PartProportionRule) = {} of String => PartProportionRule,
    )
    end
  end

  # One structured sizing consistency violation detected by `SizingEval.evaluate`.
  struct SizingIssue
    include JSON::Serializable

    getter code : String
    getter tag : String
    getter socket_id : String
    getter expected : String
    getter actual : String
    getter message : String

    def initialize(
      @code : String,
      @tag : String,
      @socket_id : String,
      @expected : String,
      @actual : String,
      @message : String,
    )
    end
  end

  # Per-tag measured placement metrics for a compiled building.
  struct PartSizingMetric
    include JSON::Serializable

    getter tag : String
    getter asset : String
    getter instance_count : Int32
    getter placed_width_m : Float32
    getter placed_height_m : Float32
    getter placed_depth_m : Float32
    getter width_ratio : Float32
    getter height_ratio : Float32
    getter door_height_ratio : Float32?
    getter max_xy_distortion : Float32
    getter score : Float32

    def initialize(
      @tag : String,
      @asset : String,
      @instance_count : Int32,
      @placed_width_m : Float32,
      @placed_height_m : Float32,
      @placed_depth_m : Float32,
      @width_ratio : Float32,
      @height_ratio : Float32,
      @door_height_ratio : Float32?,
      @max_xy_distortion : Float32,
      @score : Float32,
    )
    end
  end

  # Full sizing consistency evaluation report for one compiled `BuiltBuilding`.
  class SizingEvalReport
    include JSON::Serializable

    getter building_name : String
    getter building_width_m : Float32
    getter building_height_m : Float32
    getter building_depth_m : Float32
    getter building_aspect_wh : Float32
    getter building_aspect_score : Float32
    getter part_ratio_score : Float32
    getter door_relative_score : Float32
    getter aspect_preservation_score : Float32
    getter overall_score : Float32
    getter max_aspect_distortion : Float32
    getter clamp_hits : Int32
    getter underwater_violations : Int32
    getter parts : Array(PartSizingMetric)
    getter issues : Array(SizingIssue)

    def initialize(
      @building_name : String,
      @building_width_m : Float32,
      @building_height_m : Float32,
      @building_depth_m : Float32,
      @building_aspect_wh : Float32,
      @building_aspect_score : Float32,
      @part_ratio_score : Float32,
      @door_relative_score : Float32,
      @aspect_preservation_score : Float32,
      @overall_score : Float32,
      @max_aspect_distortion : Float32,
      @clamp_hits : Int32,
      @underwater_violations : Int32,
      @parts : Array(PartSizingMetric),
      @issues : Array(SizingIssue),
    )
    end

    def passed?(min_score : Float32 = 0.85_f32, max_distortion : Float32 = 1.25_f32) : Bool
      @overall_score >= min_score &&
        @max_aspect_distortion <= max_distortion &&
        @clamp_hits == 0 &&
        @underwater_violations == 0 &&
        @issues.empty?
    end
  end

  # Quantitative evaluator verifying that placed modular props on a `BuiltBuilding`
  # maintain concept-consistent scales, door-relative proportions, natural aspect
  # ratios (no hidden stretch/squish), zero silent scale clamping, and clean
  # waterline clearance.
  module SizingEval
    # Reads actual local-space vertex AABB directly from a binary glTF (`.glb`) file.
    def self.read_glb_bounds(path : String) : MeshBoundsMeters?
      return nil unless File.exists?(path)
      File.open(path, "rb") do |io|
        header = Bytes.new(20)
        return nil unless io.read_fully?(header)
        return nil unless String.new(header[0, 4]) == "glTF"
        chunk_len = IO::ByteFormat::LittleEndian.decode(UInt32, header[12, 4])
        json_bytes = Bytes.new(chunk_len)
        return nil unless io.read_fully?(json_bytes)
        parse_gltf_bounds(JSON.parse(String.new(json_bytes)))
      end
    rescue
      nil
    end

    # Loads GLB bounds for all unique assets referenced by `built.props`.
    def self.load_bounds_for(built : BuiltBuilding, asset_root : String) : Hash(String, MeshBoundsMeters)
      bounds_map = {} of String => MeshBoundsMeters
      built.props.each do |prop|
        next if bounds_map.has_key?(prop.asset)
        full_path = File.expand_path(prop.asset, asset_root)
        if b = read_glb_bounds(full_path)
          bounds_map[prop.asset] = b
        end
      end
      bounds_map
    end

    # Evaluates `built` against `spec` using real GLB vertex bounds.
    def self.evaluate(
      built : BuiltBuilding,
      spec : ConceptProportionSpec,
      glb_bounds : Hash(String, MeshBoundsMeters),
      *,
      water_y : Float32? = nil,
    ) : SizingEvalReport
      bldg_w = ::Math.max(0.01_f32, built.bounds.maximum.x - built.bounds.minimum.x)
      bldg_h = ::Math.max(0.01_f32, built.bounds.maximum.y - built.bounds.minimum.y)
      bldg_d = ::Math.max(0.01_f32, built.bounds.maximum.z - built.bounds.minimum.z)
      aspect_wh = bldg_w / bldg_h

      issues = [] of SizingIssue
      bldg_aspect_score = range_score(aspect_wh, spec.building_aspect_wh_min, spec.building_aspect_wh_max)
      if bldg_aspect_score < 1.0_f32
        issues << SizingIssue.new(
          code: "building_aspect_mismatch",
          tag: "building",
          socket_id: spec.name,
          expected: "#{spec.building_aspect_wh_min.round(2)}..#{spec.building_aspect_wh_max.round(2)}",
          actual: aspect_wh.round(3).to_s,
          message: "Building W/H aspect #{aspect_wh.round(2)} outside concept range"
        )
      end

      door_h = reference_door_height(built, glb_bounds)
      clamp_hits, underwater_violations, max_distort = audit_instances(built, spec, glb_bounds, water_y, issues)
      parts, part_score, door_score = evaluate_parts(built, spec, glb_bounds, bldg_w, bldg_h, door_h, issues)

      distort_limit = spec.max_aspect_distortion
      aspect_pres_score = max_distort <= distort_limit ? 1.0_f32 : ::Math.max(0_f32, 1.0_f32 - (max_distort - distort_limit) * 0.8_f32)
      clamp_penalty = ::Math.min(0.25_f32, clamp_hits.to_f32 * 0.08_f32)
      water_penalty = ::Math.min(0.25_f32, underwater_violations.to_f32 * 0.10_f32)
      overall = (
        bldg_aspect_score * 0.15_f32 +
        part_score * 0.35_f32 +
        door_score * 0.25_f32 +
        aspect_pres_score * 0.25_f32 -
        clamp_penalty -
        water_penalty
      ).clamp(0_f32, 1_f32)

      SizingEvalReport.new(
        building_name: spec.name,
        building_width_m: bldg_w.round(3),
        building_height_m: bldg_h.round(3),
        building_depth_m: bldg_d.round(3),
        building_aspect_wh: aspect_wh.round(3),
        building_aspect_score: bldg_aspect_score.round(4),
        part_ratio_score: part_score.round(4),
        door_relative_score: door_score.round(4),
        aspect_preservation_score: aspect_pres_score.round(4),
        overall_score: overall.round(4),
        max_aspect_distortion: max_distort.round(3),
        clamp_hits: clamp_hits,
        underwater_violations: underwater_violations,
        parts: parts,
        issues: issues
      )
    end

    private def self.parse_gltf_bounds(gltf : JSON::Any) : MeshBoundsMeters?
      meshes = gltf["meshes"]?.try &.as_a?
      accessors = gltf["accessors"]?.try &.as_a?
      return nil unless meshes && accessors

      mins = StaticArray[Float32::INFINITY, Float32::INFINITY, Float32::INFINITY]
      maxs = StaticArray[-Float32::INFINITY, -Float32::INFINITY, -Float32::INFINITY]
      found = false

      meshes.each do |mesh|
        mesh["primitives"]?.try(&.as_a?).try &.each do |prim|
          pos_idx = prim["attributes"]?.try(&.[]?("POSITION")).try &.as_i?
          next unless pos_idx
          acc = accessors[pos_idx]?
          next unless acc
          a_min = acc["min"]?.try &.as_a?
          a_max = acc["max"]?.try &.as_a?
          next unless a_min && a_max && a_min.size >= 3 && a_max.size >= 3
          found = true
          3.times do |axis|
            v0 = a_min[axis].as_f.to_f32
            v1 = a_max[axis].as_f.to_f32
            mins[axis] = v0 if v0 < mins[axis]
            maxs[axis] = v1 if v1 > maxs[axis]
          end
        end
      end

      return nil unless found
      MeshBoundsMeters.new(
        width: maxs[0] - mins[0],
        height: maxs[1] - mins[1],
        depth: maxs[2] - mins[2],
        min_y: mins[1],
        max_y: maxs[1]
      )
    end

    private def self.reference_door_height(
      built : BuiltBuilding,
      glb_bounds : Hash(String, MeshBoundsMeters),
    ) : Float32?
      door = built.props.find { |prop| prop.tag == "opening:door" }
      return nil unless door
      gb = glb_bounds[door.asset]? || MeshBoundsMeters.new(1_f32, 2_f32, 0.3_f32)
      gb.height * door.scale.y
    end

    private def self.audit_instances(
      built : BuiltBuilding,
      spec : ConceptProportionSpec,
      glb_bounds : Hash(String, MeshBoundsMeters),
      water_y : Float32?,
      issues : Array(SizingIssue),
    ) : {Int32, Int32, Float32}
      clamp_hits = 0
      underwater = 0
      max_distort = 1.0_f32

      built.props.each do |prop|
        if prop.clamped?
          clamp_hits += 1
          issues << SizingIssue.new(
            code: "scale_clamp_hit",
            tag: prop.tag,
            socket_id: prop.socket_id,
            expected: "unclamped fit",
            actual: "scale=(#{prop.scale.x.round(2)}, #{prop.scale.y.round(2)}, #{prop.scale.z.round(2)})",
            message: "Prop #{prop.tag} hit BuildingSolver scale clamp"
          )
        end

        distort = prop.xy_aspect_distortion
        max_distort = distort if distort > max_distort
        rule = spec.parts[prop.tag]?
        limit = rule ? rule.max_aspect_distortion : spec.max_aspect_distortion
        if distort > limit
          issues << SizingIssue.new(
            code: "aspect_distortion",
            tag: prop.tag,
            socket_id: prop.socket_id,
            expected: "<= #{limit.round(2)}x",
            actual: "#{distort.round(2)}x",
            message: "Prop #{prop.tag} distorted #{distort.round(2)}x across XY"
          )
        end

        next if water_y.nil? || (rule && rule.allow_underwater?)
        gb = glb_bounds[prop.asset]? || MeshBoundsMeters.new(1_f32, 1_f32, 1_f32)
        world_min_y = prop.position.y + gb.min_y * prop.scale.y
        if world_min_y < water_y - 0.35_f32
          underwater += 1
          issues << SizingIssue.new(
            code: "submerged_prop",
            tag: prop.tag,
            socket_id: prop.socket_id,
            expected: "min_y >= #{(water_y - 0.35_f32).round(2)}m",
            actual: "min_y=#{world_min_y.round(2)}m",
            message: "Prop #{prop.tag} extends far below water plane"
          )
        end
      end

      {clamp_hits, underwater, max_distort}
    end

    private def self.evaluate_parts(
      built : BuiltBuilding,
      spec : ConceptProportionSpec,
      glb_bounds : Hash(String, MeshBoundsMeters),
      bldg_w : Float32,
      bldg_h : Float32,
      door_h : Float32?,
      issues : Array(SizingIssue),
    ) : {Array(PartSizingMetric), Float32, Float32}
      grouped = built.props.group_by(&.tag)
      metrics = [] of PartSizingMetric
      part_scores = [] of Float32
      door_scores = [] of Float32

      grouped.each do |tag, props|
        rule = spec.parts[tag]?
        metric, p_score, d_score = evaluate_tag_group(tag, props, rule, glb_bounds, bldg_w, bldg_h, door_h, issues)
        metrics << metric
        part_scores << p_score if p_score
        door_scores << d_score if d_score
      end

      avg_part = part_scores.empty? ? 1.0_f32 : (part_scores.sum / part_scores.size.to_f32)
      avg_door = door_scores.empty? ? 1.0_f32 : (door_scores.sum / door_scores.size.to_f32)
      {metrics, avg_part, avg_door}
    end

    private def self.evaluate_tag_group(
      tag : String,
      props : Array(PropInstance),
      rule : PartProportionRule?,
      glb_bounds : Hash(String, MeshBoundsMeters),
      bldg_w : Float32,
      bldg_h : Float32,
      door_h : Float32?,
      issues : Array(SizingIssue),
    ) : {PartSizingMetric, Float32?, Float32?}
      first = props.first
      gb = glb_bounds[first.asset]? || MeshBoundsMeters.new(1_f32, 1_f32, 1_f32)
      single_w = gb.width * first.scale.x
      placed_h = gb.height * first.scale.y
      placed_d = gb.depth * first.scale.z
      placed_w = (rule && rule.aggregate_tiled_span?) ? aggregate_span_width(props, gb) : single_w

      w_ratio = placed_w / bldg_w
      h_ratio = placed_h / bldg_h
      d_ratio = door_h && door_h > 1e-4_f32 ? (placed_h / door_h) : nil
      max_dist = props.max_of(&.xy_aspect_distortion)

      part_score, door_score = score_part_rule(tag, first.socket_id, rule, w_ratio, h_ratio, d_ratio, issues)
      display_score = part_score || door_score || 1.0_f32

      metric = PartSizingMetric.new(
        tag: tag,
        asset: first.asset,
        instance_count: props.size,
        placed_width_m: placed_w.round(3),
        placed_height_m: placed_h.round(3),
        placed_depth_m: placed_d.round(3),
        width_ratio: w_ratio.round(4),
        height_ratio: h_ratio.round(4),
        door_height_ratio: d_ratio.try &.round(4),
        max_xy_distortion: max_dist.round(3),
        score: display_score.round(4)
      )
      {metric, part_score, door_score}
    end

    private def self.score_part_rule(
      tag : String,
      socket_id : String,
      rule : PartProportionRule?,
      w_ratio : Float32,
      h_ratio : Float32,
      d_ratio : Float32?,
      issues : Array(SizingIssue),
    ) : {Float32?, Float32?}
      return {nil, nil} unless rule
      checks = [] of Float32
      check_optional_range("width_ratio_mismatch", tag, socket_id, rule.width_ratio_min, rule.width_ratio_max, w_ratio, checks, issues)
      check_optional_range("height_ratio_mismatch", tag, socket_id, rule.height_ratio_min, rule.height_ratio_max, h_ratio, checks, issues)

      door_checks = [] of Float32
      if d_ratio
        check_optional_range("door_relative_height_mismatch", tag, socket_id, rule.door_height_ratio_min, rule.door_height_ratio_max, d_ratio, door_checks, issues)
      end

      part_score = checks.empty? ? nil : (checks.sum / checks.size.to_f32)
      {part_score, door_checks.first?}
    end

    private def self.check_optional_range(
      code : String,
      tag : String,
      socket_id : String,
      lo : Float32?,
      hi : Float32?,
      actual : Float32,
      out_scores : Array(Float32),
      issues : Array(SizingIssue),
    ) : Nil
      return unless lo && hi
      sc = range_score(actual, lo, hi)
      out_scores << sc
      record_ratio_issue(code, tag, socket_id, lo, hi, actual, issues) if sc < 1.0_f32
    end

    private def self.aggregate_span_width(props : Array(PropInstance), gb : MeshBoundsMeters) : Float32
      grouped = props.group_by(&.socket_id.sub(/_t\d+$/, ""))
      grouped.values.max_of do |tiles|
        tiles.sum { |prop| gb.width * prop.scale.x }
      end
    end

    private def self.range_score(value : Float32, lo : Float32, hi : Float32) : Float32
      return 1.0_f32 if value >= lo && value <= hi
      span = ::Math.max(0.05_f32, hi - lo)
      delta = value < lo ? (lo - value) : (value - hi)
      ::Math.max(0.0_f32, 1.0_f32 - delta / span)
    end

    private def self.record_ratio_issue(
      code : String,
      tag : String,
      socket_id : String,
      lo : Float32,
      hi : Float32,
      actual : Float32,
      issues : Array(SizingIssue),
    ) : Nil
      issues << SizingIssue.new(
        code: code,
        tag: tag,
        socket_id: socket_id,
        expected: "#{lo.round(3)}..#{hi.round(3)}",
        actual: actual.round(3).to_s,
        message: "Prop #{tag} #{code}: actual=#{actual.round(3)} outside [#{lo.round(3)}, #{hi.round(3)}]"
      )
    end
  end
end
