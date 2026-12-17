# frozen_string_literal: true

require 'minitest/autorun'

src_root = File.expand_path('../../src', __dir__)
$LOAD_PATH.unshift(src_root) unless $LOAD_PATH.include?(src_root)

# Reuse the standalone Geom and unit conversion stubs, including the real sampler.
require_relative 'path_sampler_test'
require 'dev_profile_assembly/core/geometry/span_builder'

module Sketchup
  Entities = Class.new unless defined?(Entities)
  Model = Class.new unless defined?(Model)
end

class SpanBuilderTest < Minitest::Test
  Geometry = DevName::ProfileAssembly::Core::Geometry
  Schema = DevName::ProfileAssembly::Core::Schema
  Builder = Geometry::SpanBuilder
  Spec = Schema::SpanMemberSpec
  EMPTY_RESULT = { group: nil, span_count: 0, face_count: 0 }.freeze

  class Model < Sketchup::Model
    attr_reader :materials, :operations, :added_layers

    def initialize
      @materials = { 'Glass' => :glass, 'Oak' => :oak }
      @added_layers = []
      @operations = []
    end

    def layers
      self
    end

    def add(name)
      added_layers << name
      name
    end

    def definitions
      self
    end

    %i[start_operation commit_operation abort_operation purge_unused].each do |name|
      define_method(name) { |*| @operations << name }
    end
  end

  class Face
    attr_reader :points

    def initialize(points)
      # SketchUp can choose the opposite winding, including on the ground plane.
      @points = points.reverse
    end

    def normal
      a, b, c = points
      (b - a).cross(c - a).normalize
    end

    def valid?
      normal.valid?
    end

    def reverse!
      points.reverse!
    end
  end

  Group = Struct.new(:entities, :name, :material, :layer, :erased) do
    def erase!
      self.erased = true
    end
  end

  class Entities < Sketchup::Entities
    attr_reader :groups, :faces

    def initialize
      @groups = []
      @faces = []
    end

    def add_group
      group = Group.new(Entities.new)
      groups << group
      group
    end

    def add_face(points)
      face = Face.new(points)
      faces << face
      face
    end
  end

  def setup
    @entities = Entities.new
    @model = Model.new
  end

  def teardown
    assert_empty @model.operations, 'The caller owns undo and definition cleanup'
  end

  def pt(x, y = 0, z = 0)
    Geom::Point3d.new(x.mm, y.mm, z.mm)
  end

  def sample(*points, closed: false, gap: 0)
    path = Geometry::PathData.new(points: points, closed: closed, segment_count: closed ? points.size : points.size - 1)
    Geometry::PathSampler.sample_span_intervals(path, clear_gap_mm: gap)
  end

  def build(intervals, spec = Spec.new, **options)
    Builder.build_into(@entities, @model, intervals, spec, **options)
  end

  def coords(point)
    [point.x, point.y, point.z].map { |value| value.to_mm.round(6) }
  end

  # Check the actual quads, independent of any SketchUp solid predicate.
  def assert_solid(group)
    faces = group.entities.faces
    assert_equal 6, faces.size
    vertices = faces.flat_map(&:points).uniq { |p| coords(p) }
    assert_equal 8, vertices.size
    center = Geom::Point3d.new(*%i[x y z].map { |axis| vertices.sum { |p| p.public_send(axis) } / 8.0 })
    edges = []
    faces.each do |face|
      assert_equal 4, face.points.size
      a, _, _, d = face.points
      assert_in_delta 0, face.normal.dot(d - a), 1.0e-9, 'Expected a planar quad'
      assert_operator face.normal.dot(a - center), :>, 0, 'Face points inward'
      loop_points = face.points.map { |p| coords(p) }
      edges.concat(loop_points.zip(loop_points.rotate))
    end
    assert_equal 12, edges.map(&:sort).uniq.size
    assert_equal 24, edges.uniq.size
    assert_equal edges.sort, edges.map(&:reverse).sort, 'Each edge must have two opposing uses'
    vertices.map { |p| coords(p) }.sort
  end

  def test_disabled_or_empty_never_creates_a_container
    assert_equal EMPTY_RESULT, build(sample(pt(0), pt(600)), Spec.new(enabled: false))
    assert_equal EMPTY_RESULT, build([])
    assert_empty @entities.groups
  end

  def test_invalid_arguments_are_rejected_before_creating_any_entities
    intervals = sample(pt(0), pt(600))
    error = Geometry::GeometryError
    assert_raises(error) { Builder.build_into(nil, @model, intervals, Spec.new) }
    assert_raises(error) { Builder.build_into(@entities, nil, intervals, Spec.new) }
    assert_raises(error) { build(intervals, Object.new) }
    assert_raises(error) { build(intervals, Spec.new(height_mm: 0)) }
    assert_raises(error) { build(intervals, Spec.new(span_type: 'custom_profile')) }
    assert_raises(error) { build(nil) }
    assert_raises(error) { build(intervals + [Object.new]) }
    { start_point: nil, end_point: pt(Float::INFINITY), length_in: Float::NAN }.each do |key, value|
      bad = intervals.first.dup
      bad[key] = value
      assert_raises(error) { build(intervals + [bad]) }
    end
    [-1, '20', Float::NAN, Float::INFINITY, Complex(1, 2)].each do |angle|
      assert_raises(error) { build(intervals, soften_angle_deg: angle) }
    end
    assert_empty @entities.groups
  end

  def test_degenerate_intervals_erase_empty_container_for_panels_and_railings
    short = sample(pt(0), pt(100)).first
    short.length_in = 0.001
    vertical = sample(pt(0), pt(0, 0, 100)).first
    near_vertical = sample(pt(0), pt(0.02, 0, 100)).first
    %w[panel picket_rail].each do |type|
      spec = Spec.new(span_type: type)
      assert_equal EMPTY_RESULT, build([short, vertical, near_vertical], spec, assembly_tag_name: 'Unused')
      assert @entities.groups.last.erased
      assert_empty @entities.groups.last.entities.groups
      assert_empty @model.added_layers
      mixed = build([vertical, *sample(pt(0), pt(240)), short], spec)
      assert_equal 1, mixed[:span_count]
      refute mixed[:group].erased
      assert_equal EMPTY_RESULT, build(sample(pt(0), pt(240)), Spec.new(span_type: type, width_mm: 0.01))
    end
  end

  def test_panel_follows_descending_ramp_or_uses_the_lower_level
    intervals = sample(pt(0, 20, 300), pt(1000, 20, 50))
    [false, true].each do |stepped|
      spec = Spec.new(width_mm: 20, height_mm: 600, vertical_offset_mm: 50,
                      lateral_offset_mm: 35, stepped_horizontal: stepped)
      result = build(intervals, spec)
      assert_equal [1, 6], result.values_at(:span_count, :face_count)
      panels = result[:group].entities.groups
      assert_equal 1, panels.size
      base = stepped ? 100 : 350
      expected = [0].product([-25, -5], [base, base + 600]) + [1000].product([-25, -5], [100, 700])
      assert_equal expected.sort, assert_solid(panels.first)
    end
  end

  def test_right_angle_and_loop_reuse_sampler_gaps_and_rotate_lateral_offset
    points = [pt(0), pt(500), pt(500, 300), pt(0, 300)]
    spec = Spec.new(lateral_offset_mm: 30, width_mm: 20, clear_gap_mm: 25, vertical_offset_mm: 0)
    [false, true].each do |closed|
      intervals = sample(*points, closed: closed, gap: spec.clear_gap_mm)
      result = build(intervals, spec)
      count = closed ? 4 : 3
      assert_equal [count, count * 6], result.values_at(:span_count, :face_count)
      solids = result[:group].entities.groups.map { |group| assert_solid(group) }
      assert_equal count, solids.size
      assert_equal [25, 475].product([-40, -20], [0, 800]), solids[0]
      assert_equal [520, 540].product([25, 275], [0, 800]), solids[1]
      assert_equal [-40, -20].product([25, 275], [0, 800]), solids[3] if closed
    end
  end

  def test_group_properties_use_member_then_assembly_and_ignore_missing_material
    intervals = sample(pt(0), pt(300))
    defaults = { assembly_material_name: 'Glass', assembly_tag_name: 'Assembly' }
    inherited = build(intervals, Spec.new(member_name: 'Infill'), group_name: '', **defaults)[:group]
    assert_equal ['Span: Infill', :glass, 'Assembly'], [inherited.name, inherited.material, inherited.layer]
    member = Spec.new(material_name: 'Oak', tag_name: 'Panel')
    custom = build(intervals, member, group_name: 'A', **defaults)[:group]
    assert_equal ['A', :oak, 'Panel'], [custom.name, custom.material, custom.layer]
    missing = build(intervals, Spec.new(material_name: 'Missing'))[:group]
    assert_nil missing.material
    assert_nil missing.layer
    assert_equal %w[Assembly Panel], @model.added_layers
  end

  def test_rails_and_vertical_pickets_fit_the_slope_without_overlap
    intervals = sample(pt(0, 0, 0), pt(480, 0, 240))
    spec = Spec.new(span_type: 'picket_rail', width_mm: 40, height_mm: 600, vertical_offset_mm: 10)
    result = build(intervals, spec)
    assert_equal [1, 36], result.values_at(:span_count, :face_count)
    bottom, top, *pickets = result[:group].entities.groups.map { |group| assert_solid(group) }
    assert_equal 4, pickets.size
    assert_equal [0].product([-20, 20], [10, 40]) + [480].product([-20, 20], [250, 280]), bottom
    assert_equal [0].product([-20, 20], [580, 610]) + [480].product([-20, 20], [820, 850]), top
    pickets.each_with_index do |points, i|
      center = 60 + i * 120
      expected = [center - 8, center + 8].flat_map do |x|
        [x].product([-8, 8], [40 + x / 2, 580 + x / 2])
      end
      assert_equal expected, points
    end
  end

  def test_short_stepped_railing_scales_picket_and_rail_dimensions
    spec = Spec.new(span_type: 'picket_rail', stepped_horizontal: true, width_mm: 20, height_mm: 80)
    result = build(sample(pt(0, 0, 50), pt(0, 12, 10)), spec)
    assert_equal [1, 18], result.values_at(:span_count, :face_count)
    bottom, top, picket = result[:group].entities.groups.map { |group| assert_solid(group) }
    assert_equal [-10, 10].product([0, 12], [110, 130]), bottom
    assert_equal [-10, 10].product([0, 12], [170, 190]), top
    assert_equal [-3, 3].product([3, 9], [130, 170]), picket

    tiny = build(sample(pt(0), pt(0.04)), spec)
    assert_equal [1, 12], tiny.values_at(:span_count, :face_count)
    tiny[:group].entities.groups.each { |rail| assert_solid(rail) }
    flat = Spec.new(span_type: 'picket_rail', height_mm: 0.08)
    assert_equal EMPTY_RESULT, build(sample(pt(0), pt(500)), flat)
  end

  def test_custom_sweep_uses_one_open_path_per_interval_and_a_copy_of_the_profile
    intervals = sample(pt(0, 0, 200), pt(300, 0, 50), pt(300, 0, 500))
    profile = Schema::ProfileSpec.new(width_mm: 42, soften_angle_deg: 5)
    spec = Spec.new(span_type: 'custom_profile', profile_spec: profile, vertical_offset_mm: 30, lateral_offset_mm: 15)
    capture_sweeps do |calls|
      result = build(intervals, spec, soften_angle_deg: 35)
      assert_equal [2, 14], result.values_at(:span_count, :face_count)
      assert_equal 2, calls.size
      calls.each do |entities, model, path, effective, save_metadata|
        assert_same result[:group].entities, entities
        assert_same @model, model
        assert_instance_of Geometry::PathData, path
        refute path.closed
        assert_equal 1, path.segment_count
        assert_equal profile.to_h.merge('soften_angle_deg' => 35.0), effective.to_h
        assert_equal false, save_metadata
      end
      assert_equal [[0, -15, 230], [300, -15, 80]], calls[0][2].points.map { |p| coords(p) }
      assert_equal [[300, -15, 80], [300, -15, 530]], calls[1][2].points.map { |p| coords(p) }
      assert_equal 5, spec.profile_spec.soften_angle_deg
    end
  end

  def test_stepped_custom_sweep_skips_collapsed_and_sub_tolerance_paths
    spec = Spec.new(span_type: 'custom_profile', profile_spec: Schema::ProfileSpec.new,
                    lateral_offset_mm: -10, stepped_horizontal: true)
    intervals = sample(pt(0, 0, 100), pt(0, 500, 20), pt(0, 500, 300))
    short = sample(pt(0), pt(0.029, 0, 200)).first
    limit = sample(pt(2500), pt(2500.03, 0, 200)).first
    capture_sweeps do |calls|
      assert_equal EMPTY_RESULT, build([short, limit, intervals.last], spec)
      assert @entities.groups.last.erased
      assert_empty calls
      result = build(intervals, spec)
      assert_equal [1, 7], result.values_at(:span_count, :face_count)
      assert_equal 1, calls.size
      assert_equal [[-10, 0, 120], [-10, 500, 120]], calls.first[2].points.map { |p| coords(p) }
    end
  end

  def test_non_finite_interval_right_raises_before_mutation
    valid_interval = sample(pt(0, 0, 0), pt(500, 0, 0)).first
    bad_vertical = Geometry::PathSampler::SpanInterval.new(
      start_point: pt(500, 0, 0),
      end_point: pt(500, 0, 600),
      start_distance_in: 500.0.mm.to_f,
      end_distance_in: 1100.0.mm.to_f,
      segment_index: 1,
      tangent: Geom::Vector3d.new(0.0, 0.0, 1.0),
      right: Geom::Vector3d.new(Float::INFINITY, 0.0, 0.0),
      up: Geom::Vector3d.new(0.0, 1.0, 0.0),
      length_in: 600.0.mm.to_f
    )
    spec = Spec.new(span_type: 'custom_profile', profile_spec: Schema::ProfileSpec.new)
    assert_raises(Geometry::GeometryError) { build([valid_interval, bad_vertical], spec) }
    assert_empty @entities.groups
  end

  private

  def capture_sweeps
    sweep = Geometry::MiterSweep.singleton_class
    original = sweep.instance_method(:build_into)
    calls = []
    sweep.remove_method(:build_into)
    sweep.define_method(:build_into) do |entities, model, path, profile, save_metadata:|
      calls << [entities, model, path, profile, save_metadata]
      { group: entities.add_group, face_count: 7 }
    end
    yield calls
  ensure
    sweep.remove_method(:build_into)
    sweep.define_method(:build_into, original)
  end
end
