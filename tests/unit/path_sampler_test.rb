# frozen_string_literal: true

require 'minitest/autorun'

src_root = File.expand_path('../../src', __dir__)
$LOAD_PATH.unshift(src_root) unless $LOAD_PATH.include?(src_root)

unless Numeric.method_defined?(:mm)
  class Numeric
    def mm
      self / 25.4
    end

    def to_mm
      self * 25.4
    end

    def degrees
      self * Math::PI / 180.0
    end
  end
end

unless defined?(Geom::Vector3d)
  module Geom
    class Vector3d
      attr_reader :x, :y, :z

      def initialize(x = 0.0, y = 0.0, z = 0.0)
        @x = Float(x)
        @y = Float(y)
        @z = Float(z)
      end

      def length
        Math.sqrt((@x * @x) + (@y * @y) + (@z * @z))
      end

      def valid?
        length > 1.0e-12
      end

      def normalize
        len = length
        raise 'Zero vector' if len <= 1.0e-12

        Vector3d.new(@x / len, @y / len, @z / len)
      end

      def reverse
        Vector3d.new(-@x, -@y, -@z)
      end

      def dot(other)
        (@x * other.x) + (@y * other.y) + (@z * other.z)
      end

      def cross(other)
        Vector3d.new(
          (@y * other.z) - (@z * other.y),
          (@z * other.x) - (@x * other.z),
          (@x * other.y) - (@y * other.x)
        )
      end

      def +(other)
        Vector3d.new(@x + other.x, @y + other.y, @z + other.z)
      end

      def -(other)
        Vector3d.new(@x - other.x, @y - other.y, @z - other.z)
      end

      def *(other)
        Vector3d.new(@x * other, @y * other, @z * other)
      end

      def parallel?(other)
        return false unless valid? && other.valid?

        cross(other).length <= 1.0e-9 * length * other.length
      end

      def samedirection?(other)
        parallel?(other) && dot(other).positive?
      end
    end

    class Point3d
      attr_reader :x, :y, :z

      def initialize(x = 0.0, y = 0.0, z = 0.0)
        @x = Float(x)
        @y = Float(y)
        @z = Float(z)
      end

      def -(other)
        Vector3d.new(@x - other.x, @y - other.y, @z - other.z)
      end

      def offset(vector, len = 1.0)
        unit_vec = vector.normalize
        Point3d.new(@x + (unit_vec.x * len), @y + (unit_vec.y * len), @z + (unit_vec.z * len))
      end

      def distance(other)
        (self - other).length
      end

      def ==(other)
        other.is_a?(Point3d) && distance(other) <= 0.001
      end
    end

    class Transformation
      attr_reader :origin, :xaxis, :yaxis, :zaxis

      def self.axes(origin, xaxis, yaxis, zaxis)
        new(origin, xaxis.normalize, yaxis.normalize, zaxis.normalize)
      end

      def self.rotation(origin, axis, angle)
        u = axis.normalize
        c = Math.cos(angle)
        s = Math.sin(angle)
        t = 1.0 - c
        rot = [
          [(t * u.x * u.x) + c, (t * u.x * u.y) - (s * u.z), (t * u.x * u.z) + (s * u.y)],
          [(t * u.x * u.y) + (s * u.z), (t * u.y * u.y) + c, (t * u.y * u.z) - (s * u.x)],
          [(t * u.x * u.z) - (s * u.y), (t * u.y * u.z) + (s * u.x), (t * u.z * u.z) + c]
        ]
        new_origin = Point3d.new(origin.x, origin.y, origin.z)
        tx = ->(v) { Vector3d.new((rot[0][0] * v.x) + (rot[0][1] * v.y) + (rot[0][2] * v.z), (rot[1][0] * v.x) + (rot[1][1] * v.y) + (rot[1][2] * v.z), (rot[2][0] * v.x) + (rot[2][1] * v.y) + (rot[2][2] * v.z)) }
        new(new_origin, tx.call(X_AXIS), tx.call(Y_AXIS), tx.call(Z_AXIS))
      end

      def initialize(origin, xaxis, yaxis, zaxis)
        @origin = origin
        @xaxis = xaxis
        @yaxis = yaxis
        @zaxis = zaxis
      end

      def *(other)
        rotate_vec = lambda do |v|
          Vector3d.new(
            (@xaxis.x * v.x) + (@yaxis.x * v.y) + (@zaxis.x * v.z),
            (@xaxis.y * v.x) + (@yaxis.y * v.y) + (@zaxis.y * v.z),
            (@xaxis.z * v.x) + (@yaxis.z * v.y) + (@zaxis.z * v.z)
          )
        end
        Transformation.new(other.origin, rotate_vec.call(other.xaxis), rotate_vec.call(other.yaxis), rotate_vec.call(other.zaxis))
      end
    end
  end

  X_AXIS = Geom::Vector3d.new(1, 0, 0) unless defined?(X_AXIS)
  Y_AXIS = Geom::Vector3d.new(0, 1, 0) unless defined?(Y_AXIS)
  Z_AXIS = Geom::Vector3d.new(0, 0, 1) unless defined?(Z_AXIS)
end

unless defined?(Sketchup) && Sketchup.respond_to?(:require)
  module Sketchup
    def self.require(path)
      Kernel.require(path)
    end
  end
end

require 'dev_profile_assembly/core/schema/profile_spec'
require 'dev_profile_assembly/core/schema/assembly_spec'
require 'dev_profile_assembly/core/schema/attribute_store'
require 'dev_profile_assembly/core/geometry/path_extractor'
require 'dev_profile_assembly/core/geometry/miter_sweep'
require 'dev_profile_assembly/core/geometry/path_sampler'

class PathSamplerTest < Minitest::Test
  PathData = DevName::ProfileAssembly::Core::Geometry::PathData
  PathSampler = DevName::ProfileAssembly::Core::Geometry::PathSampler
  GeometryError = DevName::ProfileAssembly::Core::Geometry::GeometryError
  ComponentMemberSpec = DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec

  def pt(x_mm, y_mm, z_mm)
    Geom::Point3d.new(x_mm.mm, y_mm.mm, z_mm.mm)
  end

  def right_handed_basis?(transform)
    transform.xaxis.cross(transform.yaxis).dot(transform.zaxis) > 0.99
  end

  def test_total_length_in_across_path_types
    straight = PathData.new(points: [pt(0, 0, 0), pt(2000, 0, 0)], closed: false, segment_count: 1)
    assert_in_delta 2000.0, PathSampler.total_length_in(straight).to_mm, 0.01

    l_path = PathData.new(points: [pt(0, 0, 0), pt(2000, 0, 0), pt(2000, 1500, 0)], closed: false, segment_count: 2)
    assert_in_delta 3500.0, PathSampler.total_length_in(l_path).to_mm, 0.01

    ramp = PathData.new(points: [pt(0, 0, 0), pt(3000, 0, 4000)], closed: false, segment_count: 1)
    assert_in_delta 5000.0, PathSampler.total_length_in(ramp).to_mm, 0.01

    loop_path = PathData.new(
      points: [pt(0, 0, 0), pt(2000, 0, 0), pt(2000, 1000, 0), pt(0, 1000, 0)],
      closed: true,
      segment_count: 4
    )
    assert_in_delta 6000.0, PathSampler.total_length_in(loop_path).to_mm, 0.01
  end

  def test_trim_path_open_noop_and_error_guards
    l_path = PathData.new(points: [pt(0, 0, 0), pt(1000, 0, 0), pt(1000, 1000, 0)], closed: false, segment_count: 2)
    same = PathSampler.trim_path(l_path, start_setback_mm: 0.0, end_setback_mm: 0.0)
    assert_equal l_path.points.size, same.points.size

    trimmed = PathSampler.trim_path(l_path, start_setback_mm: 200.0, end_setback_mm: 300.0)
    refute trimmed.closed
    assert_equal 3, trimmed.points.size
    assert_in_delta 1500.0, PathSampler.total_length_in(trimmed).to_mm, 0.05
    assert_in_delta 200.0, trimmed.points.first.x.to_mm, 0.05
    assert_in_delta 700.0, trimmed.points.last.y.to_mm, 0.05

    loop_path = PathData.new(
      points: [pt(0, 0, 0), pt(1000, 0, 0), pt(1000, 1000, 0), pt(0, 1000, 0)],
      closed: true,
      segment_count: 4
    )
    assert_raises(GeometryError) { PathSampler.trim_path(loop_path, start_setback_mm: 50.0) }
    assert_raises(GeometryError) { PathSampler.trim_path(l_path, start_setback_mm: 1200.0, end_setback_mm: 900.0) }
    assert_raises(GeometryError) { PathSampler.trim_path(l_path, start_setback_mm: -5.0) }
    assert_raises(GeometryError) { PathSampler.trim_path(l_path, end_setback_mm: Float::NAN) }
  end

  def test_sample_stations_modes_upright_sloped_vertical_and_closed_loop
    straight = PathData.new(points: [pt(0, 0, 0), pt(2500, 0, 0)], closed: false, segment_count: 1)

    max_spec = ComponentMemberSpec.new(spacing_mode: 'max_spacing', spacing_mm: 1000.0)
    max_stations = PathSampler.sample_stations(straight, max_spec)
    assert_equal 4, max_stations.size
    assert_equal %i[start intermediate intermediate end], max_stations.map(&:kind)

    fixed_spec = ComponentMemberSpec.new(spacing_mode: 'fixed_spacing', spacing_mm: 1000.0)
    fixed_stations = PathSampler.sample_stations(straight, fixed_spec)
    assert_equal 4, fixed_stations.size
    assert_in_delta 2000.0, fixed_stations[2].point.x.to_mm, 0.05

    l_path = PathData.new(points: [pt(0, 0, 0), pt(1000, 0, 0), pt(1000, 1000, 0)], closed: false, segment_count: 2)
    corner_only = ComponentMemberSpec.new(
      spacing_mode: 'corners_only',
      place_at_start: false,
      place_at_end: false,
      place_at_corners: true
    )
    corner_stations = PathSampler.sample_stations(l_path, corner_only)
    assert_equal [:corner], corner_stations.map(&:kind)

    ramp = PathData.new(points: [pt(0, 0, 0), pt(3000, 0, 1500)], closed: false, segment_count: 1)
    upright_spec = ComponentMemberSpec.new(
      spacing_mode: 'corners_only',
      upright_z: true,
      lateral_offset_mm: 50.0,
      vertical_offset_mm: 100.0,
      rotation_deg: 45.0
    )
    upright_stations = PathSampler.sample_stations(ramp, upright_spec)
    assert_equal 2, upright_stations.size
    upright_stations.each do |st|
      assert right_handed_basis?(st.transform), 'Upright station transform must be right-handed'
      assert_in_delta 1.0, st.transform.zaxis.z, 1.0e-6
    end

    sloped_spec = ComponentMemberSpec.new(spacing_mode: 'corners_only', upright_z: false)
    sloped_stations = PathSampler.sample_stations(ramp, sloped_spec)
    sloped_stations.each do |st|
      assert right_handed_basis?(st.transform), 'Sloped station transform must be right-handed'
      assert st.transform.zaxis.z < 0.99, 'Sloped zaxis should tilt perpendicular to ramp'
    end

    vertical = PathData.new(points: [pt(0, 0, 0), pt(0, 0, 2000)], closed: false, segment_count: 1)
    vert_stations = PathSampler.sample_stations(vertical, upright_spec)
    assert_equal 2, vert_stations.size
    vert_stations.each { |st| assert right_handed_basis?(st.transform) }

    loop_path = PathData.new(
      points: [pt(0, 0, 0), pt(2000, 0, 0), pt(2000, 2000, 0), pt(0, 2000, 0)],
      closed: true,
      segment_count: 4
    )
    loop_stations = PathSampler.sample_stations(loop_path, ComponentMemberSpec.new(spacing_mode: 'corners_only'))
    assert_equal 4, loop_stations.size
    assert(loop_stations.all? { |st| st.kind == :corner && right_handed_basis?(st.transform) })
  end

  def test_sample_span_intervals_and_gap_skip
    l_path = PathData.new(points: [pt(0, 0, 0), pt(2000, 0, 0), pt(2000, 1000, 0)], closed: false, segment_count: 2)
    stations = PathSampler.sample_stations(l_path, ComponentMemberSpec.new(spacing_mode: 'fixed_spacing', spacing_mm: 1000.0))
    spans = PathSampler.sample_span_intervals(l_path, stations: stations, clear_gap_mm: 50.0)
    assert_equal 3, spans.size
    assert_in_delta 900.0, spans[0].length_in.to_mm, 0.1
    assert_in_delta 900.0, spans[1].length_in.to_mm, 0.1
    assert_in_delta 900.0, spans[2].length_in.to_mm, 0.1

    loop_path = PathData.new(
      points: [pt(0, 0, 0), pt(1000, 0, 0), pt(1000, 1000, 0), pt(0, 1000, 0)],
      closed: true,
      segment_count: 4
    )
    loop_spans = PathSampler.sample_span_intervals(loop_path, clear_gap_mm: 20.0)
    assert_equal 4, loop_spans.size
    assert(loop_spans.all? { |sp| (sp.length_in.to_mm - 960.0).abs < 0.1 })

    skipped = PathSampler.sample_span_intervals(l_path, clear_gap_mm: 600.0)
    assert_equal 1, skipped.size # 1000mm segment skipped, 2000mm segment leaves 800mm
    assert_in_delta 800.0, skipped.first.length_in.to_mm, 0.1
  end
end
