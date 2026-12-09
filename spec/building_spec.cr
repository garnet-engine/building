require "spec"
require "../src/garnet-building"

private alias B = Garnet::Building

describe Garnet::Building do
  describe B::WangGrid do
    it "computes 4-bit Wang corner masks and extracts non-rectangular chamfered and curved loops" do
      spec = B::StorySpec.new(rows: [
        ".CI.",
        "IIR.",
        "PP..",
      ])
      grid = B::WangGrid.from_story(spec, 0, 2.0_f32, B::SplatWeights::LAYER0, B::SplatWeights::LAYER0, B::SplatWeights::LAYER0)

      # Corner (2, 1) touches NW=(1,0)=C(enclosed), NE=(2,0)=I(enclosed), SE=(2,1)=R(enclosed), SW=(1,1)=I(enclosed) => 0b1111 = 15
      grid.wang_mask(2, 1, &.enclosed?).should eq(15_u8)
      # Corner (0, 0) touches nothing => 0
      grid.wang_mask(0, 0, &.enclosed?).should eq(0_u8)

      enclosed_loops = grid.extract_loops(B::EdgeKind::ExteriorWall, &.enclosed?)
      enclosed_loops.size.should eq(1)
      edges = enclosed_loops.first.edges
      # Non-rectangular L-shape with chamfer + 3-segment curved corner has > 6 edges
      edges.size.should be > 6
      edges.any?(&.curved?).should be_true
      edges.any?(&.corner_style.chamfer?).should be_true

      # Every edge normal must be unit-length and point outward from centroid on average
      center = enclosed_loops.first.centroid
      outward_sum = 0_f32
      edges.each do |edge|
        edge.normal.length.should be_close(1.0_f32, 0.001_f32)
        outward_sum += (edge.midpoint - center).dot(edge.normal)
      end
      outward_sum.should be > 0_f32
    end
  end

  describe B::BuildingSolver do
    it "builds a multi-story chamfered over-water stilt building with extruded openings, flared roof, stairs, and socketed micro-props" do
      theme = B::BuildingTheme.new(
        name: "baloa_archipelago",
        cell_size: 2.0_f32,
        story_height: 2.8_f32,
        default_roof_style: B::RoofStyle::FlaredPacific,
        props: {
          "opening:door"   => [B::PropRule.new("assets/models/kit_door.glb", fit_width: true, fit_height: true, nominal_width: 1.2_f32, nominal_height: 2.1_f32)],
          "opening:window" => [B::PropRule.new("assets/models/kit_window.glb", fit_width: true, fit_height: true, nominal_width: 1.1_f32, nominal_height: 1.3_f32)],
          "porch:railing"  => [B::PropRule.new("assets/models/kit_railing.glb", fit_width: true, nominal_width: 2.0_f32)],
          "roof:finial"    => [B::PropRule.new("assets/models/kit_finial.glb")],
          "dress:awning"   => [B::PropRule.new("assets/models/kit_awning.glb", fit_width: true, nominal_width: 1.8_f32)],
          "dress:lantern"  => [B::PropRule.new("assets/models/kit_lantern.glb")],
        }
      )

      doc = B::BuildingDocument.new(
        name: "baloa_longhouse",
        theme: "baloa_archipelago",
        seed: 42_u64,
        base_elevation: 1.6_f32,
        foundation: B::FoundationStyle::Auto,
        roof_style: B::RoofStyle::TieredGable,
        stories: [
          B::StorySpec.new(rows: [
            ".CIIC.",
            "CIIIIC",
            "KPPPPK",
          ]),
          B::StorySpec.new(rows: [
            ".CIIC.",
            ".CIIC.",
            "......",
          ]),
        ],
        openings: [
          B::OpeningSpec.new(story: 0, side: "south", along: 0.5_f32, kind: B::OpeningKind::Door, width: 1.35_f32, height: 2.15_f32, awning: true, lantern: true),
        ],
        stairs: [
          B::StairSpec.new(x: 0_f32, z: 3.0_f32, facing: "south", width: 2.1_f32, from_story: 0, style: B::StairStyle::Grand),
        ]
      )

      # Sample seabed sloping below water_y = 0.0 so Auto selects WaterStilts
      seabed = ->(_x : Float32, z : Float32) { -0.8_f32 - z * 0.05_f32 }
      built = B::BuildingSolver.build(doc, theme, height_sampler: seabed, water_y: 0.0_f32)

      wall = built.wall_mesh.should_not be_nil
      roof = built.roof_mesh.should_not be_nil
      floor = built.floor_mesh.should_not be_nil

      wall.colors.should_not be_nil
      roof.colors.should_not be_nil
      floor.colors.should_not be_nil
      wall.normals.should_not be_nil
      wall.uvs.should_not be_nil

      # Stilts should extend cleanly below seabed (-0.8)
      floor.bounds.minimum.y.should be < -1.0_f32
      # Multi-story tiered roof rises well above second story (1.6 + 2 * 2.8 = 7.2)
      roof.bounds.maximum.y.should be > 8.5_f32

      # Micro-props resolved deterministically across doors, windows, awnings, lanterns, railings, finials
      tags = built.props.map(&.tag).uniq!
      tags.should contain("opening:door")
      tags.should contain("opening:window")
      tags.should contain("dress:awning")
      tags.should contain("dress:lantern")
      tags.should contain("porch:railing")
      tags.should contain("roof:finial")

      # Deterministic rebuild with same seed produces identical prop placements
      built_again = B::BuildingSolver.build(doc, theme, height_sampler: seabed, water_y: 0.0_f32)
      built_again.props.size.should eq(built.props.size)
      built_again.props.first.position.should eq(built.props.first.position)
    end

    it "supports round towers with conical roofs, stone plinth foundations, and prop overrides" do
      theme = B::BuildingTheme.new(
        name: "coastal_stone",
        default_roof_style: B::RoofStyle::Hip,
        props: {
          "roof:finial" => [B::PropRule.new("default_finial.glb")],
        }
      )
      doc = B::BuildingDocument.new(
        name: "watchtower",
        seed: 7_u64,
        base_elevation: 0.5_f32,
        foundation: B::FoundationStyle::StoneBase,
        stories: [
          B::StorySpec.new(rows: [
            "TT",
            "TT",
          ]),
        ],
        prop_overrides: {
          "s0_cone_finial" => "custom_beacon.glb",
        }
      )

      built = B::BuildingSolver.build(doc, theme, height_sampler: ->(_x : Float32, _z : Float32) { 0.0_f32 })
      built.wall_mesh.should_not be_nil
      built.roof_mesh.should_not be_nil
      built.floor_mesh.should_not be_nil
      built.props.any? { |prop| prop.asset == "custom_beacon.glb" }.should be_true
    end

    it "builds CrossGableSaddle roofs, BoulderBase foundations, porch awnings, brows, banners, and eave lanterns" do
      theme = B::BuildingTheme.new(
        name: "baloa_concept",
        props: {
          "porch:awning"        => [B::PropRule.new("awning.glb", fit_width: true, nominal_width: 2.0_f32)],
          "dress:banner"        => [B::PropRule.new("banner.glb")],
          "dress:lantern"       => [B::PropRule.new("lantern.glb")],
          "roof:finial"         => [B::PropRule.new("finial.glb")],
          "roof:gable_pediment" => [B::PropRule.new("pediment.glb", fit_width: true, nominal_width: 3.2_f32)],
          "stair:balustrade"    => [B::PropRule.new("balustrade.glb")],
          "porch:valance"       => [B::PropRule.new("valance.glb", fit_width: true, nominal_width: 2.1_f32)],
          "dress:textiles"      => [B::PropRule.new("textiles.glb")],
          "dress:garland"       => [B::PropRule.new("garland.glb", fit_width: true, nominal_width: 2.0_f32)],
        }
      )
      doc = B::BuildingDocument.new(
        name: "ceremonial_hall",
        seed: 99_u64,
        base_elevation: 0.9_f32,
        foundation: B::FoundationStyle::BoulderBase,
        roof_style: B::RoofStyle::CrossGableSaddle,
        porch_awning: true,
        porch_brow: true,
        banners: true,
        eave_lanterns: true,
        gable_pediment: true,
        porch_valance: true,
        dyed_textiles: true,
        shell_garland: true,
        stories: [
          B::StorySpec.new(rows: ["CIIIC", "CIIIC", "KPPPK"]),
        ],
        openings: [
          B::OpeningSpec.new(story: 0, side: "south", along: 0.5_f32, kind: B::OpeningKind::Door, width: 1.5_f32, height: 2.2_f32),
        ],
        stairs: [
          B::StairSpec.new(x: 0_f32, z: 3.2_f32, facing: "south", width: 2.4_f32, from_story: 0, style: B::StairStyle::Grand),
        ]
      )
      built = B::BuildingSolver.build(doc, theme, height_sampler: ->(_x : Float32, _z : Float32) { 0.0_f32 })
      tags = built.props.map(&.tag).uniq!
      tags.should contain("porch:awning")
      tags.should contain("dress:banner")
      tags.should contain("dress:lantern")
      tags.should contain("roof:gable_pediment")
      tags.should contain("stair:balustrade")
      tags.should contain("porch:valance")
      tags.should contain("dress:textiles")
      tags.should contain("dress:garland")
      balustrades = built.props.select { |prop| prop.tag == "stair:balustrade" }
      balustrades.size.should eq(2)
      balustrades.all? { |prop| prop.position.x.abs > 1.2_f32 }.should be_true
      # CrossGableSaddle emits 4 finial sockets (2 main ridge + 2 cross-gable ridge)
      built.props.count { |prop| prop.tag == "roof:finial" }.should eq(4)
    end

    it "round-trips BuildingTheme and BuildingDocument through JSON cleanly" do
      theme = B::BuildingTheme.new(name: "baloa", cell_size: 2.2_f32, default_roof_style: B::RoofStyle::FlaredPacific)
      parsed_theme = B::BuildingTheme.from_json(theme.to_json)
      parsed_theme.name.should eq("baloa")
      parsed_theme.cell_size.should be_close(2.2_f32, 0.001_f32)
      parsed_theme.default_roof_style.should eq(B::RoofStyle::FlaredPacific)

      doc = B::BuildingDocument.new(
        name: "cottage",
        theme: "baloa",
        stories: [B::StorySpec.new(rows: ["CIIC", "PPPP"])],
        openings: [B::OpeningSpec.new(side: "south", kind: B::OpeningKind::Door, awning: true)]
      )
      parsed_doc = B::BuildingDocument.from_json(doc.to_json)
      parsed_doc.name.should eq("cottage")
      parsed_doc.stories.first.rows.should eq(["CIIC", "PPPP"])
      parsed_doc.openings.first.awning?.should be_true
    end

    it "tiles wide props cleanly without aspect distortion and evaluates sizing consistency" do
      theme = B::BuildingTheme.new(
        name: "coastal_tiled",
        props: {
          "opening:door"     => [B::PropRule.new("door.glb", fit_width: true, fit_height: true, nominal_width: 1.35_f32, nominal_height: 2.1_f32, max_aspect_distortion: 1.2_f32)],
          "porch:awning"     => [B::PropRule.new("awning.glb", fit_width: true, uniform_scale: true, tile_width: true, nominal_width: 2.2_f32, nominal_height: 0.9_f32)],
          "dress:garland"    => [B::PropRule.new("garland.glb", fit_width: true, uniform_scale: true, tile_width: true, nominal_width: 2.0_f32, nominal_height: 0.72_f32)],
          "stair:balustrade" => [B::PropRule.new("balustrade.glb", uniform_scale: true, nominal_width: 0.5_f32, nominal_height: 1.35_f32, scale: 1.4_f32)],
        }
      )
      doc = B::BuildingDocument.new(
        name: "stilt_hut",
        seed: 42_u64,
        base_elevation: 1.75_f32,
        foundation: B::FoundationStyle::WaterStilts,
        porch_awning: true,
        porch_brow: true,
        shell_garland: true,
        stories: [
          B::StorySpec.new(rows: ["CIIC", "IIII", "KPPK"]),
        ],
        openings: [
          B::OpeningSpec.new(story: 0, side: "south", along: 0.5_f32, kind: B::OpeningKind::Door, width: 1.35_f32, height: 2.1_f32),
        ],
        stairs: [
          B::StairSpec.new(x: 0_f32, z: 3.3_f32, facing: "south", width: 2.4_f32, from_story: 0, style: B::StairStyle::Grand),
        ]
      )

      # Deep seabed below water_y = -0.32 should not drag balustrades underwater
      built = B::BuildingSolver.build(doc, theme, height_sampler: ->(_x : Float32, _z : Float32) { -2.2_f32 }, water_y: -0.32_f32)
      garlands = built.props.select { |prop| prop.tag == "dress:garland" }
      garlands.size.should be >= 2
      garlands.all? { |prop| prop.xy_aspect_distortion <= 1.01_f32 }.should be_true

      awnings = built.props.select { |prop| prop.tag == "porch:awning" }
      awnings.size.should be >= 2
      awnings.all? { |prop| prop.xy_aspect_distortion <= 1.01_f32 }.should be_true

      balustrades = built.props.select { |prop| prop.tag == "stair:balustrade" }
      balustrades.size.should eq(2)
      balustrades.all? { |prop| prop.position.y >= -0.45_f32 }.should be_true

      bounds = {
        "door.glb"       => B::MeshBoundsMeters.new(1.35_f32, 2.1_f32, 0.32_f32),
        "awning.glb"     => B::MeshBoundsMeters.new(2.2_f32, 0.9_f32, 1.1_f32),
        "garland.glb"    => B::MeshBoundsMeters.new(2.0_f32, 0.72_f32, 0.23_f32, min_y: -0.72_f32, max_y: 0_f32),
        "balustrade.glb" => B::MeshBoundsMeters.new(0.5_f32, 1.35_f32, 1.57_f32),
      }
      spec = B::ConceptProportionSpec.new(
        name: "stilt_hut",
        building_aspect_wh_min: 0.75_f32,
        building_aspect_wh_max: 1.35_f32,
        max_aspect_distortion: 1.2_f32,
        parts: {
          "opening:door"  => B::PartProportionRule.new(width_ratio_min: 0.08_f32, width_ratio_max: 0.22_f32, height_ratio_min: 0.14_f32, height_ratio_max: 0.30_f32),
          "dress:garland" => B::PartProportionRule.new(width_ratio_min: 0.45_f32, width_ratio_max: 0.90_f32, aggregate_tiled_span: true),
        }
      )
      report = B::SizingEval.evaluate(built, spec, bounds, water_y: -0.32_f32)
      report.passed?.should be_true
      report.clamp_hits.should eq(0)
      report.underwater_violations.should eq(0)
      report.max_aspect_distortion.should be <= 1.2_f32
    end
  end
end
