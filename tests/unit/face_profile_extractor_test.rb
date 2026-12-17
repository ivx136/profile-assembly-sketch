# frozen_string_literal: true

require 'minitest/autorun'

class FaceProfileExtractorTest < Minitest::Test
  # Ruby's wrapped load keeps the extension, its dependencies and all SketchUp
  # stand-ins in one private namespace regardless of the test file load order.
  module Sandbox
    module Sketchup
      def self.require(path)
        Kernel.load(File.expand_path("../../src/#{path}.rb", __dir__), Sandbox)
      end

      Vertex = Struct.new(:position)
      Loop = Struct.new(:vertices)
      Face = Struct.new(:outer_loop, :loops, :valid?)
    end

    module Geom
      # Provide SketchUp unit conversion only on dot products, without patching Numeric.
      Inches = Struct.new(:to_f) do
        def to_mm
          to_f * 25.4
        end
      end

      Vector3d = Struct.new(:x, :y, :z) do
        def +(other)
          Vector3d.new(x + other.x, y + other.y, z + other.z)
        end

        def dot(other)
          Inches.new(x * other.x + y * other.y + z * other.z)
        end

        def cross(other)
          Vector3d.new(y * other.z - z * other.y, z * other.x - x * other.z, x * other.y - y * other.x)
        end

        def valid?
          dot(self).to_f.positive?
        end

        def normalize
          length = Math.sqrt(dot(self).to_f)
          Vector3d.new(x / length, y / length, z / length)
        end

        def parallel?(other)
          product = cross(other)
          product.dot(product).to_f < 1.0e-18
        end
      end

      Point3d = Struct.new(:x, :y, :z) do
        def -(other)
          Vector3d.new(x - other.x, y - other.y, z - other.z)
        end

        def transform(transformation)
          m = transformation.to_a
          Point3d.new(*3.times.map do |i|
            (x * m[i] + y * m[i + 4] + z * m[i + 8] + m[i + 12]) / m[15]
          end)
        end
      end

      Transformation = Struct.new(:to_a)
    end

    X_AXIS = Geom::Vector3d.new(1, 0, 0)
    Y_AXIS = Geom::Vector3d.new(0, 1, 0)
    Z_AXIS = Geom::Vector3d.new(0, 0, 1)
    Sketchup.require 'dev_profile_assembly/core/geometry/face_profile_extractor'
  end

  Core = Sandbox::DevName::ProfileAssembly::Core
  Extractor = Core::Geometry::FaceProfileExtractor
  Error = Core::Geometry::FaceExtractionError
  RECTANGLE = [[0, 0], [100, 0], [100, 50], [0, 50]].freeze
  ANGLE = [[0, 0], [80, 0], [80, 10], [20, 10], [20, 50], [0, 50]].freeze

  def face(coords = RECTANGLE, valid: true, holes: 0)
    vertices = coords.map do |x, y, z|
      position = Sandbox::Geom::Point3d.new(x / 25.4, y / 25.4, (z || 0) / 25.4)
      Sandbox::Sketchup::Vertex.new(position)
    end
    outer = Sandbox::Sketchup::Loop.new(vertices)
    Sandbox::Sketchup::Face.new(outer, [outer] + Array.new(holes), valid)
  end

  def transform(x: [1, 0, 0], y: [0, 1, 0], z: [0, 0, 1], origin: [0, 0, 0], scale_w: 1.0)
    Sandbox::Geom::Transformation.new([*x, 0, *y, 0, *z, 0, *origin, scale_w])
  end

  def assert_profile(expected, result)
    assert_equal expected, result.fetch(:points_mm)
    assert_equal expected.size, result.fetch(:vertex_count)
    assert_equal expected.map(&:first).max, result.fetch(:width_mm)
    assert_equal expected.map(&:last).max, result.fetch(:height_mm)
    assert result.values.flatten.all? { |v| v.is_a?(Float) && v.finite? && v >= 0 && v == v.round(3) }
    points = result.fetch(:points_mm)
    assert_equal [0, 0], points.transpose.map(&:min)
    twice_area = points.zip(points.rotate).sum { |(x, y), (u, v)| x * v - y * u }
    assert_operator twice_area, :>, 0
    Core::Schema::ProfileSpec.new(preset: 'custom', **result.except(:vertex_count)).validate!
  end

  def test_selection_ignores_other_entities_and_invalid_faces
    selection = [Object.new, face(valid: false), face, nil].each
    assert_profile RECTANGLE, Extractor.extract_from_selection(selection)
  end

  def test_invalid_selections_and_faces_raise_geometry_error
    assert_operator Error, :<, Core::Geometry::GeometryError
    [nil, Object.new, [], [nil, Object.new, face(valid: false)]].each do |selection|
      assert_raises(Error) { Extractor.extract_from_selection(selection) }
    end
    [nil, Object.new, face(valid: false), face(holes: 1)].each do |invalid|
      assert_raises(Error) { Extractor.extract(invalid) }
    end
  end

  def test_selection_stops_at_second_valid_face
    selection = Enumerator.new do |stream|
      stream << face << face
      flunk 'Selection was read after encountering a second face'
    end
    assert_raises(Error) { Extractor.extract_from_selection(selection) }
  end

  def test_horizontal_face_preserves_world_xy_for_both_windings
    points = ANGLE.map { |x, y| [x - 1.0e8, y + 2.0e8, -1234] }
    assert_profile ANGLE, Extractor.extract(face(points))
    assert_profile ANGLE, Extractor.extract(face(points.reverse))
  end

  def test_vertical_concave_face_preserves_world_up_even_from_a_reflex_corner
    points = ANGLE.rotate(2).map { |u, v| [10, u - 30, v - 80] }
    assert_profile ANGLE.rotate(2), Extractor.extract(face(points))
  end

  def test_inclined_face_uses_true_distances_and_world_up
    points = ANGLE.map { |u, v| [0.6 * u - 0.48 * v, 0.8 * u + 0.36 * v, 0.8 * v] }
    assert_profile ANGLE, Extractor.extract(face(points))
    reversed = ANGLE.reverse.map { |u, v| [80 - u, v] }
    assert_profile reversed, Extractor.extract(face(points.reverse))
  end

  def test_parent_rotation_translation_and_nonuniform_scale
    parent = transform(x: [0, 2, 0], y: [0, 0, 3], z: [1, 0, 0], origin: [120, -50, 10])
    source = face(ANGLE)
    expected = ANGLE.map { |u, v| [2 * u, 3 * v] }
    assert_profile expected, Extractor.extract(source, transformation: parent)
    assert_profile ANGLE, Extractor.extract(source)
  end

  def test_parent_shear_changes_the_plane_and_the_projected_outline
    parent = transform(y: [0.5, 3, 4])
    expected = ANGLE.map { |u, v| [u + 0.5 * v, 5 * v] }
    assert_profile expected, Extractor.extract(face(ANGLE), transformation: parent)
  end

  def test_mirrored_horizontal_face_normalizes_ccw_without_losing_reflection
    parent = transform(x: [-2, 0, 0], scale_w: 2.0)
    expected = ANGLE.reverse.map { |u, v| [80 - u, v / 2.0] }
    assert_profile expected, Extractor.extract(face(ANGLE), transformation: parent)
  end

  def test_mirrored_vertical_face_follows_transformed_loop_winding
    parent = transform(x: [-1, 0, 0])
    points = ANGLE.map { |u, v| [u, 0, v] }
    assert_profile ANGLE, Extractor.extract(face(points), transformation: parent)
  end

  def test_rejects_wrong_type_nonfinite_and_singular_transforms_even_if_xy_survives
    invalid = [false, Object.new, transform(z: [1, 1, 0]), transform(scale_w: 0),
               transform(z: [0, 0, 1.0e-9]), transform(z: [0, 0, -1.0e-10]),
               transform(origin: [0, Float::NAN, 0]), transform(x: [Float::INFINITY, 0, 0])]
    invalid.each { |parent| assert_raises(Error) { Extractor.extract(face, transformation: parent) } }
    assert_profile RECTANGLE, Extractor.extract(face, transformation: transform(z: [0, 0, -1.1e-9]))
  end

  def test_removes_neighbors_at_tolerance_and_across_closing_edge_before_rounding
    points = [[0, 0], [0, 0], [0.0254, 0], [100, 0], [100.0254, 0], *RECTANGLE.drop(2), [-0.01, 0], [0, 0]]
    assert_profile RECTANGLE, Extractor.extract(face(points))
  end

  def test_thin_face_fails_even_if_vertices_are_far_apart_and_area_is_large
    points = [[0, 0], [200, 0], [100, 0.0254]]
    assert_raises(Error) { Extractor.extract(face(points)) }
    assert_raises(Error) { Extractor.extract(face(points.map(&:reverse))) }
  end

  def test_rounding_is_relative_to_retained_bounds
    points = [[-0.0004, 8], [10.1232, 8], [10.1232, 12.4446], [-0.0004, 12.4446]]
    expected = [[0, 0], [10.124, 0], [10.124, 4.445], [0, 4.445]]
    assert_profile expected, Extractor.extract(face(points))
  end

  def test_rejects_nonfinite_degenerate_and_collapsed_boundaries
    [[], [[1, 2]], [[1, 2], [3, 4]], [[0, 0], [1, 1], [2, 2]],
     [[0, 0], [1, 1], [0, 0], [1, 1]], [[0, 0], [200, 0], [0, 0.02]],
     [[0, 0], [10, 0.02], [100, 0]], [[0, 0], [0.5, 0], [0, 0.5]],
     [[0, 0], [10, 0], [Float::NAN, 3]], [[0, 0], [10, 0], [0, Float::INFINITY]]].each do |points|
      assert_raises(Error, points.inspect) { Extractor.extract(face(points)) }
    end
  end

  def test_translates_profile_validation_errors_for_short_rounded_edges_and_crossings
    [[[0, 0], [0.0304, 0], *RECTANGLE.drop(1)], [[0, 0], [10, 20], [0, 10], [30, 0]]].each do |points|
      error = assert_raises(Error) { Extractor.extract(face(points)) }
      assert_instance_of Core::Schema::ProfileSpec::ValidationError, error.cause
    end
  end
end
