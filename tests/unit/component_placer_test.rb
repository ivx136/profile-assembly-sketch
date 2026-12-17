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

      def angle_between(other)
        a = normalize
        b = other.normalize
        cosine = (a.x * b.x) + (a.y * b.y) + (a.z * b.z)
        cosine = -1.0 if cosine < -1.0
        cosine = 1.0 if cosine > 1.0
        Math.acos(cosine)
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
        tx = lambda do |v|
          Vector3d.new(
            (rot[0][0] * v.x) + (rot[0][1] * v.y) + (rot[0][2] * v.z),
            (rot[1][0] * v.x) + (rot[1][1] * v.y) + (rot[1][2] * v.z),
            (rot[2][0] * v.x) + (rot[2][1] * v.y) + (rot[2][2] * v.z)
          )
        end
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
        Transformation.new(
          other.origin,
          rotate_vec.call(other.xaxis),
          rotate_vec.call(other.yaxis),
          rotate_vec.call(other.zaxis)
        )
      end
    end
  end

  X_AXIS = Geom::Vector3d.new(1, 0, 0) unless defined?(X_AXIS)
  Y_AXIS = Geom::Vector3d.new(0, 1, 0) unless defined?(Y_AXIS)
  Z_AXIS = Geom::Vector3d.new(0, 0, 1) unless defined?(Z_AXIS)
end

if defined?(Geom::Vector3d) && !Geom::Vector3d.method_defined?(:angle_between)
  module Geom
    class Vector3d
      def angle_between(other)
        a = normalize
        b = other.normalize
        cosine = (a.x * b.x) + (a.y * b.y) + (a.z * b.z)
        cosine = -1.0 if cosine < -1.0
        cosine = 1.0 if cosine > 1.0
        Math.acos(cosine)
      end
    end
  end
end

unless defined?(Sketchup) && Sketchup.respond_to?(:require)
  module Sketchup
    def self.require(path)
      Kernel.require(path)
    end
  end
end

unless defined?(Sketchup::Model) && Sketchup::Model.method_defined?(:definitions)
  module Sketchup
    class Vertex
      attr_reader :position

      def initialize(position)
        @position = position
      end

      def valid?
        true
      end
    end

    class Edge
      attr_reader :vertices, :faces
      attr_accessor :soft, :smooth

      def initialize(vertex_a, vertex_b)
        @vertices = [vertex_a, vertex_b]
        @faces = []
        @soft = false
        @smooth = false
      end

      def soft?
        @soft
      end

      def smooth?
        @smooth
      end

      def valid?
        true
      end

      def attach_face(face)
        @faces << face
      end
    end

    class Face
      attr_reader :vertices, :edges, :normal

      def initialize(vertices, normal)
        @vertices = vertices
        @edges = []
        @normal = normal
      end

      def valid?
        true
      end

      def reverse!
        @normal = @normal.reverse
        self
      end

      def add_edge(edge)
        @edges << edge
      end
    end

    class Entities
      include Enumerable

      attr_reader :faces, :edges, :groups, :instances
      attr_accessor :fail_add_face, :fail_add_face_on_call

      def initialize
        @faces = []
        @edges = []
        @groups = []
        @instances = []
        @vertices = {}
        @edge_map = {}
        @add_face_calls = 0
        @fail_add_face = false
        @fail_add_face_on_call = nil
      end

      def each(&block)
        @faces.each(&block)
        @edges.each(&block)
        @instances.each(&block)
        @groups.each(&block)
        self
      end

      def size
        @faces.size + @edges.size + @instances.size + @groups.size
      end
      alias length size

      def empty?
        size.zero?
      end

      def add_face(points, *rest)
        @add_face_calls += 1
        return nil if @fail_add_face
        return nil if @fail_add_face_on_call == @add_face_calls

        coordinates = rest.empty? ? points : [points, *rest]
        return nil unless coordinates.is_a?(Array) && coordinates.size >= 3

        vertices = coordinates.map { |point| vertex_for(point) }
        return nil if vertices.map(&:object_id).uniq.size < 3

        normal = polygon_normal(vertices)
        return nil unless normal.valid?

        face = Sketchup::Face.new(vertices, normal)
        vertices.each_with_index do |vertex, index|
          following = vertices[(index + 1) % vertices.size]
          edge = edge_for(vertex, following)
          edge.attach_face(face)
          face.add_edge(edge)
        end
        @faces << face
        face
      end

      def add_instance(definition, transform)
        instance = Sketchup::ComponentInstance.new(definition, transform)
        @instances << instance
        instance
      end

      def add_group
        group = Sketchup::Group.new
        @groups << group
        group
      end

      private

      def vertex_for(point)
        key = [point.x, point.y, point.z].map { |value| value.to_f.round(9) }
        @vertices[key] ||= Sketchup::Vertex.new(point)
      end

      def edge_for(vertex_a, vertex_b)
        key = [vertex_a.object_id, vertex_b.object_id].sort
        @edge_map[key] ||= begin
          edge = Sketchup::Edge.new(vertex_a, vertex_b)
          @edges << edge
          edge
        end
      end

      def polygon_normal(vertices)
        nx = 0.0
        ny = 0.0
        nz = 0.0
        vertices.each_with_index do |vertex, index|
          a = vertex.position
          b = vertices[(index + 1) % vertices.size].position
          nx += (a.y - b.y) * (a.z + b.z)
          ny += (a.z - b.z) * (a.x + b.x)
          nz += (a.x - b.x) * (a.y + b.y)
        end
        vector = Geom::Vector3d.new(nx, ny, nz)
        vector.valid? ? vector.normalize : Geom::Vector3d.new(0.0, 0.0, 0.0)
      end
    end

    class ComponentDefinition
      attr_reader :name, :entities, :dictionaries
      attr_writer :valid_flag, :group_flag, :image_flag

      def initialize(name, valid: true, group: false, image: false)
        @name = name
        @entities = Sketchup::Entities.new
        @dictionaries = {}
        @valid_flag = valid
        @group_flag = group
        @image_flag = image
      end

      def valid?
        @valid_flag
      end

      def group?
        @group_flag
      end

      def image?
        @image_flag
      end

      def attribute_dictionary(name, create = false)
        return @dictionaries[name] if @dictionaries.key?(name)
        return nil unless create

        @dictionaries[name] = {}
      end
    end

    class ComponentInstance
      attr_reader :definition, :transform
      attr_accessor :material

      def initialize(definition, transform)
        @definition = definition
        @transform = transform
        @material = nil
      end

      def valid?
        true
      end
    end

    unless defined?(Sketchup::Group)
      class Group
        attr_accessor :name, :material, :layer
        attr_reader :entities, :dictionaries

        def initialize(valid: true)
          @valid = valid
          @dictionaries = {}
          @entities = Sketchup::Entities.new
          @name = ''
          @material = nil
          @layer = nil
        end

        def valid?
          @valid
        end

        def attribute_dictionary(name, create = false)
          return @dictionaries[name] if @dictionaries.key?(name)
          return nil unless create

          @dictionaries[name] = {}
        end
      end
    else
      class Group
        unless method_defined?(:entities)
          attr_accessor :name, :material, :layer

          def entities
            @entities ||= Sketchup::Entities.new
          end
        end
      end
    end

    class Material
      attr_reader :name

      def initialize(name)
        @name = name
      end

      def valid?
        true
      end
    end

    class Materials
      def initialize
        @items = {}
      end

      def [](name)
        @items[name.to_s]
      end

      def add(name)
        key = name.to_s
        @items[key] ||= Material.new(key)
      end

      def size
        @items.size
      end
    end

    class Layer
      attr_reader :name

      def initialize(name)
        @name = name
      end

      def valid?
        true
      end
    end

    class Layers
      attr_reader :add_calls

      def initialize
        @items = {}
        @add_calls = []
      end

      def [](name)
        @items[name.to_s]
      end

      def add(name)
        key = name.to_s
        @add_calls << key
        @items[key] ||= Layer.new(key)
      end

      def size
        @items.size
      end
    end

    class DefinitionList
      include Enumerable

      attr_reader :purge_calls
      attr_accessor :fail_new_definition_face_on_call

      def initialize
        @items = []
        @by_name = {}
        @purge_calls = 0
        @fail_new_definition_face_on_call = nil
      end

      def each(&block)
        @items.each(&block)
      end

      def [](name)
        @by_name[name.to_s]
      end

      def add(name)
        base_name = name.to_s
        final_name = base_name
        suffix = 1
        while @by_name.key?(final_name)
          final_name = "#{base_name}_#{suffix}"
          suffix += 1
        end
        definition = Sketchup::ComponentDefinition.new(final_name)
        if @fail_new_definition_face_on_call
          definition.entities.fail_add_face_on_call = @fail_new_definition_face_on_call
        end
        register(definition)
      end

      def register(definition)
        @items << definition
        @by_name[definition.name.to_s] = definition
        definition
      end

      def remove(definition)
        @items.delete(definition)
        key = definition.name.to_s
        @by_name.delete(key) if @by_name[key].equal?(definition)
        definition
      end

      def purge_unused
        @purge_calls += 1
        nil
      end

      def size
        @items.size
      end
      alias length size
    end

    class Model
      attr_reader :definitions, :materials, :layers, :operation_calls

      def initialize
        @definitions = Sketchup::DefinitionList.new
        @materials = Sketchup::Materials.new
        @layers = Sketchup::Layers.new
        @operation_calls = { start: 0, commit: 0, abort: 0 }
      end

      def start_operation(*)
        @operation_calls[:start] += 1
        true
      end

      def commit_operation
        @operation_calls[:commit] += 1
        true
      end

      def abort_operation
        @operation_calls[:abort] += 1
        true
      end
    end
  end
end

require 'dev_profile_assembly/core/schema/profile_spec'
require 'dev_profile_assembly/core/schema/assembly_spec'
require 'dev_profile_assembly/core/schema/attribute_store'
require 'dev_profile_assembly/core/geometry/path_extractor'
require 'dev_profile_assembly/core/geometry/miter_sweep'
require 'dev_profile_assembly/core/geometry/path_sampler'
require 'dev_profile_assembly/core/geometry/component_placer'

class ComponentPlacerTest < Minitest::Test
  ComponentPlacer = DevName::ProfileAssembly::Core::Geometry::ComponentPlacer
  PathSampler = DevName::ProfileAssembly::Core::Geometry::PathSampler
  GeometryError = DevName::ProfileAssembly::Core::Geometry::GeometryError
  ComponentMemberSpec = DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec
  ProfileSpec = DevName::ProfileAssembly::Core::Schema::ProfileSpec
  ValidationError = DevName::ProfileAssembly::Core::Schema::AssemblySpec::ValidationError
  DICTIONARY_NAME = 'DevName_ProfileAssembly'

  def station(origin = Geom::Point3d.new(0.0, 0.0, 0.0), x_axis: X_AXIS, y_axis: Y_AXIS, z_axis: Z_AXIS)
    transform = Geom::Transformation.axes(origin, x_axis, y_axis, z_axis)
    station_with_transform(transform, origin)
  end

  def station_with_transform(transform, origin = Geom::Point3d.new(0.0, 0.0, 0.0))
    PathSampler::Station.new(
      point: origin,
      tangent: Y_AXIS,
      right: X_AXIS,
      up: Z_AXIS,
      distance_in: 0.0,
      segment_index: 0,
      kind: :start,
      transform: transform
    )
  end

  def assert_no_side_effects(model)
    assert_equal({ start: 0, commit: 0, abort: 0 }, model.operation_calls)
    assert_equal 0, model.definitions.purge_calls
  end

  def assert_close_coords(expected, actual, message = nil)
    assert_in_delta expected.x, actual.x, 1.0e-9, message
    assert_in_delta expected.y, actual.y, 1.0e-9, message
    assert_in_delta expected.z, actual.z, 1.0e-9, message
  end

  def unique_positions(entities)
    entities.faces.flat_map(&:vertices).map(&:position).uniq do |point|
      [point.x.round(9), point.y.round(9), point.z.round(9)]
    end
  end

  def extents_in(entities)
    positions = unique_positions(entities)
    {
      x: positions.map(&:x).minmax,
      y: positions.map(&:y).minmax,
      z: positions.map(&:z).minmax
    }
  end

  def solid_manifold?(entities)
    return false if entities.faces.empty?
    return false if entities.edges.empty?

    entities.edges.all? { |edge| edge.faces.size == 2 }
  end

  def face_centroid(face)
    count = face.vertices.size.to_f
    sx = face.vertices.sum { |vertex| vertex.position.x } / count
    sy = face.vertices.sum { |vertex| vertex.position.y } / count
    sz = face.vertices.sum { |vertex| vertex.position.z } / count
    Geom::Point3d.new(sx, sy, sz)
  end

  def assert_outward_normals(entities, center)
    entities.faces.each do |face|
      centroid = face_centroid(face)
      outward = Geom::Vector3d.new(
        centroid.x - center.x,
        centroid.y - center.y,
        centroid.z - center.z
      )
      assert face.normal.dot(outward).positive?,
             "Expected outward normal #{[face.normal.x, face.normal.y, face.normal.z].inspect} " \
             "at #{[centroid.x, centroid.y, centroid.z].inspect}"
    end
  end

  def add_triangle(entities)
    entities.add_face(
      [
        Geom::Point3d.new(0.0, 0.0, 0.0),
        Geom::Point3d.new(1.0, 0.0, 0.0),
        Geom::Point3d.new(0.0, 1.0, 0.0)
      ]
    )
  end

  def add_solid_box_faces(entities)
    x0 = -0.5
    x1 = 0.5
    y0 = -0.5
    y1 = 0.5
    z0 = 0.0
    z1 = 1.0
    bottom = [
      Geom::Point3d.new(x0, y0, z0),
      Geom::Point3d.new(x1, y0, z0),
      Geom::Point3d.new(x1, y1, z0),
      Geom::Point3d.new(x0, y1, z0)
    ]
    top = [
      Geom::Point3d.new(x0, y0, z1),
      Geom::Point3d.new(x1, y0, z1),
      Geom::Point3d.new(x1, y1, z1),
      Geom::Point3d.new(x0, y1, z1)
    ]
    entities.add_face(bottom)
    entities.add_face(top)
    entities.add_face([bottom[0], bottom[1], top[1], top[0]])
    entities.add_face([bottom[2], bottom[3], top[3], top[2]])
    entities.add_face([bottom[3], bottom[0], top[0], top[3]])
    entities.add_face([bottom[1], bottom[2], top[2], top[1]])
  end

  def test_disabled_component_and_empty_stations_return_empty_result_without_mutation
    model = Sketchup::Model.new
    entities = Sketchup::Entities.new

    disabled = ComponentMemberSpec.new(enabled: false, source_type: 'parametric_box')
    result = ComponentPlacer.build_into(entities, model, [station], disabled)
    assert_equal({ group: nil, instances: [], instance_count: 0, definition_name: nil }, result)
    assert_empty entities.groups
    assert_equal 0, model.definitions.size

    disabled_definition = ComponentMemberSpec.new(
      enabled: false, source_type: 'definition', definition_name: 'Missing'
    )
    result = ComponentPlacer.build_into(entities, model, [station], disabled_definition)
    assert_equal({ group: nil, instances: [], instance_count: 0, definition_name: nil }, result)
    assert_empty entities.groups
    assert_equal 0, model.definitions.size

    empty_spec = ComponentMemberSpec.new(source_type: 'parametric_cylinder')
    result = ComponentPlacer.build_into(entities, model, [], empty_spec)
    assert_equal({ group: nil, instances: [], instance_count: 0, definition_name: nil }, result)
    assert_empty entities.groups
    assert_equal 0, model.definitions.size
    assert_no_side_effects(model)
  end

  def test_definition_source_rejects_missing_group_image_and_invalid_before_mutation
    model = Sketchup::Model.new
    entities = Sketchup::Entities.new

    missing = ComponentMemberSpec.new(source_type: 'definition', definition_name: 'Missing')
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, [station], missing) }
    assert_empty entities.groups

    group_definition = Sketchup::ComponentDefinition.new('GroupLike', group: true)
    model.definitions.register(group_definition)
    group_spec = ComponentMemberSpec.new(source_type: 'definition', definition_name: 'GroupLike')
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, [station], group_spec) }
    assert_empty entities.groups

    image_definition = Sketchup::ComponentDefinition.new('ImageLike', image: true)
    model.definitions.register(image_definition)
    image_spec = ComponentMemberSpec.new(source_type: 'definition', definition_name: 'ImageLike')
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, [station], image_spec) }
    assert_empty entities.groups

    invalid_definition = Sketchup::ComponentDefinition.new('InvalidLike', valid: false)
    model.definitions.register(invalid_definition)
    invalid_spec = ComponentMemberSpec.new(source_type: 'definition', definition_name: 'InvalidLike')
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, [station], invalid_spec) }
    assert_empty entities.groups
    assert_equal 3, model.definitions.size
    assert_no_side_effects(model)
  end

  def test_definition_source_places_instances_with_transforms
    model = Sketchup::Model.new
    definition = model.definitions.add('Chair')
    add_triangle(definition.entities)
    entities = Sketchup::Entities.new
    spec = ComponentMemberSpec.new(
      member_name: 'Chair Post',
      source_type: 'definition',
      definition_name: 'Chair'
    )
    first_origin = Geom::Point3d.new(1.5, 2.0, 0.0)
    second_origin = Geom::Point3d.new(5.0, -3.0, 12.0)
    rotated_x = Geom::Vector3d.new(0.0, 1.0, 0.0)
    rotated_y = Geom::Vector3d.new(-1.0, 0.0, 0.0)
    stations = [
      station(first_origin),
      station(second_origin, x_axis: rotated_x, y_axis: rotated_y, z_axis: Z_AXIS)
    ]

    result = ComponentPlacer.build_into(entities, model, stations, spec)

    assert_equal 1, entities.groups.size
    group = result[:group]
    assert_same entities.groups.first, group
    assert_equal 'Component: Chair Post', group.name
    assert_equal 2, result[:instances].size
    assert_equal 2, result[:instance_count]
    assert_equal 'Chair', result[:definition_name]
    assert_equal 1, model.definitions.size
    instances = group.entities.instances
    assert_equal 2, instances.size
    result[:instances].zip(stations).each do |instance, source_station|
      assert instance.valid?
      assert_same definition, instance.definition
      assert_close_coords(source_station.transform.origin, instance.transform.origin)
      assert_close_coords(source_station.transform.xaxis, instance.transform.xaxis)
      assert_close_coords(source_station.transform.yaxis, instance.transform.yaxis)
      assert_close_coords(source_station.transform.zaxis, instance.transform.zaxis)
    end
    assert_no_side_effects(model)
  end

  def test_left_handed_degenerate_and_non_finite_station_transforms_raise_before_mutation
    model = Sketchup::Model.new
    entities = Sketchup::Entities.new
    spec = ComponentMemberSpec.new(source_type: 'parametric_box', width_mm: 60.0, depth_mm: 60.0)
    origin = Geom::Point3d.new(0.0, 0.0, 0.0)
    valid_station = station
    mirrored = station_with_transform(
      Geom::Transformation.axes(
        Geom::Point3d.new(4.0, 0.0, 0.0),
        X_AXIS,
        Y_AXIS,
        Geom::Vector3d.new(0.0, 0.0, -1.0)
      )
    )

    assert_raises(GeometryError) do
      ComponentPlacer.build_into(entities, model, [valid_station, mirrored], spec)
    end
    assert_empty entities.groups
    assert_equal 0, model.definitions.size

    degenerate = station_with_transform(
      Geom::Transformation.new(origin, Geom::Vector3d.new(0.0, 0.0, 0.0), Y_AXIS, Z_AXIS)
    )
    collinear = station_with_transform(
      Geom::Transformation.new(origin, X_AXIS, Geom::Vector3d.new(2.0, 0.0, 0.0), Z_AXIS)
    )
    nan_origin = station_with_transform(
      Geom::Transformation.new(Geom::Point3d.new(Float::NAN, 0.0, 0.0), X_AXIS, Y_AXIS, Z_AXIS)
    )
    infinite_origin = station_with_transform(
      Geom::Transformation.new(Geom::Point3d.new(Float::INFINITY, 0.0, 0.0), X_AXIS, Y_AXIS, Z_AXIS)
    )
    nan_axis = station_with_transform(
      Geom::Transformation.new(origin, Geom::Vector3d.new(Float::NAN, 0.0, 0.0), Y_AXIS, Z_AXIS)
    )
    infinite_axis = station_with_transform(
      Geom::Transformation.new(origin, X_AXIS, Geom::Vector3d.new(0.0, Float::INFINITY, 0.0), Z_AXIS)
    )

    [degenerate, collinear, nan_origin, infinite_origin, nan_axis, infinite_axis].each do |bad_station|
      assert_raises(GeometryError) do
        ComponentPlacer.build_into(entities, model, [bad_station], spec)
      end
    end
    assert_empty entities.groups
    assert_equal 0, model.definitions.size
    assert_no_side_effects(model)
  end

  def test_argument_validation_fail_fast_before_mutation
    model = Sketchup::Model.new
    entities = Sketchup::Entities.new
    spec = ComponentMemberSpec.new(source_type: 'parametric_box')
    stations = [station]

    assert_raises(GeometryError) { ComponentPlacer.build_into(Object.new, model, stations, spec) }
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, Object.new, stations, spec) }
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, stations, ProfileSpec.new) }
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, nil, spec) }
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, { a: station }, spec) }
    assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, [Object.new], spec) }

    bad_transform_station = station_with_transform(nil)
    assert_raises(GeometryError) do
      ComponentPlacer.build_into(entities, model, [bad_transform_station], spec)
    end

    invalid_spec = ComponentMemberSpec.new(source_type: 'parametric_box', width_mm: -10.0)
    assert_raises(ValidationError) do
      ComponentPlacer.build_into(entities, model, stations, invalid_spec)
    end
    assert_empty entities.groups
    assert_equal 0, model.definitions.size
    assert_no_side_effects(model)
  end

  def test_parametric_dimensions_and_cylinder_chord_below_tolerance_rejected_before_mutation
    model = Sketchup::Model.new
    entities = Sketchup::Entities.new
    stations = [station]
    too_small_specs = [
      ComponentMemberSpec.new(source_type: 'parametric_box', width_mm: 0.01, depth_mm: 60.0, height_mm: 1000.0),
      ComponentMemberSpec.new(source_type: 'parametric_box', width_mm: 60.0, depth_mm: 0.01, height_mm: 1000.0),
      ComponentMemberSpec.new(
        source_type: 'parametric_box', width_mm: 60.0, depth_mm: 60.0, height_mm: 0.01
      ),
      ComponentMemberSpec.new(
        source_type: 'parametric_cylinder', width_mm: 0.1, depth_mm: 0.1, height_mm: 1000.0
      )
    ]

    too_small_specs.each do |spec|
      assert_raises(GeometryError) { ComponentPlacer.build_into(entities, model, stations, spec) }
    end
    assert_empty entities.groups
    assert_equal 0, model.definitions.size
    assert_no_side_effects(model)
  end

  def test_parametric_box_geometry_normals_manifold_metadata_and_deterministic_name
    model = Sketchup::Model.new
    entities = Sketchup::Entities.new
    spec = ComponentMemberSpec.new(
      member_name: 'Timber Post',
      source_type: 'parametric_box',
      width_mm: 60.126,
      depth_mm: 80.0,
      height_mm: 1000.5
    )

    result = ComponentPlacer.build_into(entities, model, [station], spec)

    assert_equal 'PA_Box_60.13x80.00x1000.50', result[:definition_name]
    definition = result[:group].entities.instances.first.definition
    assert_equal 'PA_Box_60.13x80.00x1000.50', definition.name
    refute_includes definition.name, ' '
    assert_equal 1, model.definitions.size

    metadata = definition.attribute_dictionary(DICTIONARY_NAME, false)
    refute_nil metadata
    assert_equal 'ComponentPlacer', metadata['generated_by']
    assert_equal 'parametric_box', metadata['source_type']
    assert_in_delta 60.126, metadata['width_mm'], 1.0e-9
    assert_in_delta 80.0, metadata['depth_mm'], 1.0e-9
    assert_in_delta 1000.5, metadata['height_mm'], 1.0e-9

    box_entities = definition.entities
    assert_equal 6, box_entities.faces.size
    assert_equal 12, box_entities.edges.size
    assert_equal 8, unique_positions(box_entities).size
    assert solid_manifold?(box_entities), 'Expected manifold box definition'

    width_in = spec.width_mm.mm.to_f
    depth_in = spec.depth_mm.mm.to_f
    height_in = spec.height_mm.mm.to_f
    extents = extents_in(box_entities)
    assert_in_delta(-width_in / 2.0, extents[:x].first, 1.0e-9)
    assert_in_delta(width_in / 2.0, extents[:x].last, 1.0e-9)
    assert_in_delta(-depth_in / 2.0, extents[:y].first, 1.0e-9)
    assert_in_delta(depth_in / 2.0, extents[:y].last, 1.0e-9)
    assert_in_delta(0.0, extents[:z].first, 1.0e-9)
    assert_in_delta(height_in, extents[:z].last, 1.0e-9)

    bottom_face = box_entities.faces.find { |face| face.vertices.all? { |v| v.position.z.abs <= 1.0e-9 } }
    top_face = box_entities.faces.find do |face|
      face.vertices.all? { |v| (v.position.z - height_in).abs <= 1.0e-9 }
    end
    refute_nil bottom_face
    refute_nil top_face
    assert_in_delta(-1.0, bottom_face.normal.z, 1.0e-9)
    assert_in_delta(1.0, top_face.normal.z, 1.0e-9)
    assert_outward_normals(box_entities, Geom::Point3d.new(0.0, 0.0, height_in / 2.0))
    assert_no_side_effects(model)
  end

  def test_parametric_box_reuses_existing_definition_without_duplication
    model = Sketchup::Model.new
    spec = ComponentMemberSpec.new(
      member_name: 'Post',
      source_type: 'parametric_box',
      width_mm: 60.0,
      depth_mm: 60.0,
      height_mm: 1000.0
    )
    first_entities = Sketchup::Entities.new
    second_entities = Sketchup::Entities.new

    first = ComponentPlacer.build_into(first_entities, model, [station], spec)
    second = ComponentPlacer.build_into(
      second_entities, model, [station(Geom::Point3d.new(10.0, 0.0, 0.0))], spec
    )

    assert_equal 1, model.definitions.size
    assert_equal 'PA_Box_60.00x60.00x1000.00', first[:definition_name]
    assert_equal first[:definition_name], second[:definition_name]
    first_definition = first[:group].entities.instances.first.definition
    second_definition = second[:group].entities.instances.first.definition
    assert_same first_definition, second_definition
    assert_equal 1, model.definitions.to_a.size
    assert_equal 6, first_definition.entities.faces.size
    assert_no_side_effects(model)
  end

  def test_parametric_definition_conflict_with_user_definition_and_suffixed_reuse
    model = Sketchup::Model.new
    base_name = 'PA_Box_60.00x60.00x1000.00'
    user_definition = model.definitions.add(base_name)
    add_triangle(user_definition.entities)
    spec = ComponentMemberSpec.new(
      member_name: 'Post',
      source_type: 'parametric_box',
      width_mm: 60.0,
      depth_mm: 60.0,
      height_mm: 1000.0
    )

    first_entities = Sketchup::Entities.new
    first = ComponentPlacer.build_into(first_entities, model, [station], spec)

    assert_equal "#{base_name}_1", first[:definition_name]
    assert_equal 2, model.definitions.size
    assert_equal 1, user_definition.entities.faces.size
    assert_nil user_definition.attribute_dictionary(DICTIONARY_NAME, false)
    generated = model.definitions["#{base_name}_1"]
    refute_nil generated
    assert_equal 6, generated.entities.faces.size
    assert solid_manifold?(generated.entities), 'Expected generated fallback definition to be solid'
    assert_equal 'ComponentPlacer', generated.attribute_dictionary(DICTIONARY_NAME, false)['generated_by']

    second_entities = Sketchup::Entities.new
    second = ComponentPlacer.build_into(second_entities, model, [station], spec)
    assert_equal "#{base_name}_1", second[:definition_name]
    assert_equal 2, model.definitions.size
    assert_same generated, second[:group].entities.instances.first.definition
    assert_no_side_effects(model)
  end

  def test_foreign_solid_and_corrupt_generated_definitions_are_not_reused
    model = Sketchup::Model.new
    foreign_name = 'PA_Cyl_80.00x40.00x900.00'
    foreign_definition = model.definitions.add(foreign_name)
    add_solid_box_faces(foreign_definition.entities)
    assert solid_manifold?(foreign_definition.entities)
    assert_nil foreign_definition.attribute_dictionary(DICTIONARY_NAME, false)

    cylinder_spec = ComponentMemberSpec.new(
      member_name: 'Steel Column',
      source_type: 'parametric_cylinder',
      width_mm: 80.0,
      depth_mm: 40.0,
      height_mm: 900.0
    )
    cylinder_entities = Sketchup::Entities.new
    cylinder_result = ComponentPlacer.build_into(cylinder_entities, model, [station], cylinder_spec)
    assert_equal "#{foreign_name}_1", cylinder_result[:definition_name]
    assert_equal 2, model.definitions.size

    corrupt_name = 'PA_Box_70.00x70.00x1000.00'
    corrupt_definition = model.definitions.add(corrupt_name)
    add_triangle(corrupt_definition.entities)
    metadata = corrupt_definition.attribute_dictionary(DICTIONARY_NAME, true)
    metadata['generated_by'] = 'ComponentPlacer'
    metadata['source_type'] = 'parametric_box'
    metadata['width_mm'] = 70.0
    metadata['depth_mm'] = 70.0
    metadata['height_mm'] = 1000.0

    box_spec = ComponentMemberSpec.new(
      member_name: 'Post',
      source_type: 'parametric_box',
      width_mm: 70.0,
      depth_mm: 70.0,
      height_mm: 1000.0
    )
    box_entities = Sketchup::Entities.new
    box_result = ComponentPlacer.build_into(box_entities, model, [station], box_spec)
    assert_equal "#{corrupt_name}_1", box_result[:definition_name]
    assert_equal 4, model.definitions.size
    assert_equal 1, corrupt_definition.entities.faces.size

    second_box_entities = Sketchup::Entities.new
    second_box = ComponentPlacer.build_into(second_box_entities, model, [station], box_spec)
    assert_equal "#{corrupt_name}_1", second_box[:definition_name]
    assert_equal 4, model.definitions.size
    assert_no_side_effects(model)
  end

  def test_add_face_failure_removes_partial_parametric_definition_without_orphans
    model = Sketchup::Model.new
    model.definitions.fail_new_definition_face_on_call = 3
    entities = Sketchup::Entities.new
    spec = ComponentMemberSpec.new(
      member_name: 'Post',
      source_type: 'parametric_box',
      width_mm: 60.0,
      depth_mm: 60.0,
      height_mm: 1000.0
    )

    assert_raises(GeometryError) do
      ComponentPlacer.build_into(entities, model, [station], spec)
    end
    assert_empty entities.groups
    assert_equal 0, model.definitions.size
    assert_no_side_effects(model)
  end

  def test_parametric_cylinder_geometry_normals_soft_vertical_edges_and_reuse
    model = Sketchup::Model.new
    entities = Sketchup::Entities.new
    spec = ComponentMemberSpec.new(
      member_name: 'Steel Column',
      source_type: 'parametric_cylinder',
      width_mm: 80.0,
      depth_mm: 40.0,
      height_mm: 900.0
    )

    result = ComponentPlacer.build_into(entities, model, [station], spec)

    assert_equal 'PA_Cyl_80.00x40.00x900.00', result[:definition_name]
    definition = result[:group].entities.instances.first.definition
    metadata = definition.attribute_dictionary(DICTIONARY_NAME, false)
    refute_nil metadata
    assert_equal 'ComponentPlacer', metadata['generated_by']
    assert_equal 'parametric_cylinder', metadata['source_type']
    assert_in_delta 80.0, metadata['width_mm'], 1.0e-9
    assert_in_delta 40.0, metadata['depth_mm'], 1.0e-9
    assert_in_delta 900.0, metadata['height_mm'], 1.0e-9

    cylinder_entities = definition.entities
    cap_faces, side_faces = cylinder_entities.faces.partition { |face| face.vertices.size > 4 }
    assert_equal 2, cap_faces.size
    side_count = side_faces.size
    assert side_count >= 16
    assert(side_faces.all? { |face| face.vertices.size == 4 })
    assert solid_manifold?(cylinder_entities), 'Expected manifold cylinder definition'
    assert_equal side_count * 3, cylinder_entities.edges.size

    width_in = spec.width_mm.mm.to_f
    depth_in = spec.depth_mm.mm.to_f
    height_in = spec.height_mm.mm.to_f
    extents = extents_in(cylinder_entities)
    assert_in_delta(-width_in / 2.0, extents[:x].first, 1.0e-9)
    assert_in_delta(width_in / 2.0, extents[:x].last, 1.0e-9)
    assert_in_delta(-depth_in / 2.0, extents[:y].first, 1.0e-9)
    assert_in_delta(depth_in / 2.0, extents[:y].last, 1.0e-9)
    assert_in_delta(0.0, extents[:z].first, 1.0e-9)
    assert_in_delta(height_in, extents[:z].last, 1.0e-9)

    bottom_cap = cap_faces.find { |face| face.vertices.all? { |v| v.position.z.abs <= 1.0e-9 } }
    top_cap = cap_faces.find do |face|
      face.vertices.all? { |v| (v.position.z - height_in).abs <= 1.0e-9 }
    end
    refute_nil bottom_cap
    refute_nil top_cap
    assert_in_delta(-1.0, bottom_cap.normal.z, 1.0e-9)
    assert_in_delta(1.0, top_cap.normal.z, 1.0e-9)
    assert(side_faces.all? { |face| face.normal.z.abs <= 1.0e-9 })
    assert_outward_normals(cylinder_entities, Geom::Point3d.new(0.0, 0.0, height_in / 2.0))

    vertical_edges = cylinder_entities.edges.select do |edge|
      zs = edge.vertices.map { |vertex| vertex.position.z }
      zs.max - zs.min > 1.0e-6
    end
    assert_equal side_count, vertical_edges.size
    assert(vertical_edges.all? { |edge| edge.soft? && edge.smooth? },
           'Expected all vertical cylinder edges to be softened and smoothed')

    second_entities = Sketchup::Entities.new
    second = ComponentPlacer.build_into(second_entities, model, [station], spec)
    assert_equal 1, model.definitions.size
    assert_same definition, second[:group].entities.instances.first.definition
    assert_no_side_effects(model)
  end

  def test_material_tag_fallback_priority_missing_lookup_and_group_name
    model = Sketchup::Model.new
    model.materials.add('AssemblySteel')
    model.materials.add('Oak')
    entities = Sketchup::Entities.new
    stations = [station]

    fallback_spec = ComponentMemberSpec.new(
      member_name: 'Post',
      source_type: 'parametric_box',
      material_name: '',
      tag_name: ''
    )
    fallback = ComponentPlacer.build_into(
      entities,
      model,
      stations,
      fallback_spec,
      assembly_material_name: 'AssemblySteel',
      assembly_tag_name: 'AssemblyPosts'
    )
    assert_equal 'Component: Post', fallback[:group].name
    assert_equal 'AssemblySteel', fallback[:group].material.name
    assert_equal 'AssemblyPosts', fallback[:group].layer.name

    override_spec = ComponentMemberSpec.new(
      member_name: 'Column',
      source_type: 'parametric_box',
      material_name: 'Oak',
      tag_name: 'Columns'
    )
    override = ComponentPlacer.build_into(
      entities,
      model,
      stations,
      override_spec,
      assembly_material_name: 'AssemblySteel',
      assembly_tag_name: 'AssemblyPosts',
      group_name: 'Custom Column Group'
    )
    assert_equal 'Custom Column Group', override[:group].name
    assert_equal 'Oak', override[:group].material.name
    assert_equal 'Columns', override[:group].layer.name

    missing_material_spec = ComponentMemberSpec.new(
      member_name: 'Ghost',
      source_type: 'parametric_box',
      material_name: 'MissingMaterial',
      tag_name: ''
    )
    layers_before = model.layers.size
    layer_calls_before = model.layers.add_calls.size
    missing = ComponentPlacer.build_into(
      entities,
      model,
      stations,
      missing_material_spec,
      assembly_material_name: 'AssemblySteel',
      assembly_tag_name: ''
    )
    assert_nil missing[:group].material
    assert_nil missing[:group].layer
    assert_equal layers_before, model.layers.size
    assert_equal layer_calls_before, model.layers.add_calls.size
    assert_equal 3, entities.groups.size
    assert_no_side_effects(model)
  end

  def test_parametric_reuse_rejects_mutated_geometry_metadata_mismatch_and_reuses_suffixed_after_gap
    model = Sketchup::Model.new
    spec60 = ComponentMemberSpec.new(
      member_name: 'Post60',
      source_type: 'parametric_box',
      width_mm: 60.0,
      depth_mm: 60.0,
      height_mm: 900.0
    )

    # Case 1: Mutated geometry (120 mm box carrying stale 60 mm metadata) must NOT be reused
    mutated_def = model.definitions.add('PA_Box_60.00x60.00x900.00')
    ComponentPlacer.send(:build_box, mutated_def.entities, 120.0.mm.to_f, 60.0.mm.to_f, 900.0.mm.to_f)
    ComponentPlacer.send(:write_definition_metadata, mutated_def, spec60)

    e1 = Sketchup::Entities.new
    r1 = ComponentPlacer.build_into(e1, model, [station], spec60)
    assert_equal 'PA_Box_60.00x60.00x900.00_1', r1[:definition_name]
    reused_def = r1[:group].entities.instances.first.definition
    refute_same mutated_def, reused_def

    # Case 2: Base name freed (gap) while _1 still matches -> must reuse _1 without creating a duplicate
    model.definitions.remove(mutated_def)
    defs_before = model.definitions.size
    e2 = Sketchup::Entities.new
    r2 = ComponentPlacer.build_into(e2, model, [station], spec60)
    assert_equal 'PA_Box_60.00x60.00x900.00_1', r2[:definition_name]
    assert_same reused_def, r2[:group].entities.instances.first.definition
    assert_equal defs_before, model.definitions.size

    # Case 3: Matching geometry but mismatched width_mm metadata -> must NOT be reused
    reused_def.attribute_dictionary('DevName_ProfileAssembly', false)['width_mm'] = 80.0
    e3 = Sketchup::Entities.new
    r3 = ComponentPlacer.build_into(e3, model, [station], spec60)
    assert_equal 'PA_Box_60.00x60.00x900.00', r3[:definition_name]
    refute_same reused_def, r3[:group].entities.instances.first.definition
    assert_no_side_effects(model)
  end

  def test_parametric_reuse_rejects_shape_swap_tapered_total_width_and_corrupt_vertices
    model = Sketchup::Model.new
    box_spec = ComponentMemberSpec.new(
      member_name: 'Box80',
      source_type: 'parametric_box',
      width_mm: 80.0,
      depth_mm: 80.0,
      height_mm: 1000.0
    )
    cyl_spec = ComponentMemberSpec.new(
      member_name: 'Cyl80x40',
      source_type: 'parametric_cylinder',
      width_mm: 80.0,
      depth_mm: 40.0,
      height_mm: 1000.0
    )

    # 1. Cylinder geometry carrying box metadata with identical bounds -> must NOT be reused
    cyl_as_box = model.definitions.add('PA_Box_80.00x80.00x1000.00')
    ComponentPlacer.send(:build_cylinder, cyl_as_box.entities, 80.0.mm.to_f, 80.0.mm.to_f, 1000.0.mm.to_f)
    ComponentPlacer.send(:write_definition_metadata, cyl_as_box, box_spec)
    r1 = ComponentPlacer.build_into(Sketchup::Entities.new, model, [station], box_spec)
    refute_same cyl_as_box, r1[:group].entities.instances.first.definition
    model.definitions.remove(r1[:group].entities.instances.first.definition)
    model.definitions.remove(cyl_as_box)

    # 2. Box geometry carrying cylinder metadata with identical bounds -> must NOT be reused
    box_as_cyl = model.definitions.add('PA_Cyl_80.00x40.00x1000.00')
    ComponentPlacer.send(:build_box, box_as_cyl.entities, 80.0.mm.to_f, 40.0.mm.to_f, 1000.0.mm.to_f)
    ComponentPlacer.send(:write_definition_metadata, box_as_cyl, cyl_spec)
    r2 = ComponentPlacer.build_into(Sketchup::Entities.new, model, [station], cyl_spec)
    refute_same box_as_cyl, r2[:group].entities.instances.first.definition
    model.definitions.remove(r2[:group].entities.instances.first.definition)
    model.definitions.remove(box_as_cyl)

    # 3. Tapered box (top shrunk 50%, bounds still identical) -> must NOT be reused
    tapered_box = model.definitions.add('PA_Box_80.00x80.00x1000.00')
    hw = 40.0.mm.to_f
    ht = 20.0.mm.to_f
    hh = 1000.0.mm.to_f
    bot = [
      Geom::Point3d.new(-hw, -hw, 0.0), Geom::Point3d.new(hw, -hw, 0.0),
      Geom::Point3d.new(hw, hw, 0.0), Geom::Point3d.new(-hw, hw, 0.0)
    ]
    top = [
      Geom::Point3d.new(-ht, -ht, hh), Geom::Point3d.new(ht, -ht, hh),
      Geom::Point3d.new(ht, ht, hh), Geom::Point3d.new(-ht, ht, hh)
    ]
    tapered_box.entities.add_face(bot.reverse)
    tapered_box.entities.add_face(top)
    4.times do |idx|
      nxt = (idx + 1) % 4
      tapered_box.entities.add_face([bot[idx], bot[nxt], top[nxt], top[idx]])
    end
    ComponentPlacer.send(:write_definition_metadata, tapered_box, box_spec)
    r3 = ComponentPlacer.build_into(Sketchup::Entities.new, model, [station], box_spec)
    refute_same tapered_box, r3[:group].entities.instances.first.definition
    model.definitions.remove(r3[:group].entities.instances.first.definition)
    model.definitions.remove(tapered_box)

    # 4. Total width 80.04 mm (0.04 mm = 0.00157" > 0.001" total delta) -> must NOT be reused
    wide_box = model.definitions.add('PA_Box_80.00x80.00x1000.00')
    ComponentPlacer.send(:build_box, wide_box.entities, 80.04.mm.to_f, 80.0.mm.to_f, 1000.0.mm.to_f)
    ComponentPlacer.send(:write_definition_metadata, wide_box, box_spec)
    r4 = ComponentPlacer.build_into(Sketchup::Entities.new, model, [station], box_spec)
    refute_same wide_box, r4[:group].entities.instances.first.definition
    model.definitions.remove(r4[:group].entities.instances.first.definition)
    model.definitions.remove(wide_box)

    # 5. Modified elliptical cylinder (top ring scaled 50%) -> must NOT be reused
    tapered_cyl = model.definitions.add('PA_Cyl_80.00x40.00x1000.00')
    bot_ring = ComponentPlacer.send(:ring_points, 40.0.mm.to_f, 20.0.mm.to_f, 0.0)
    top_ring = ComponentPlacer.send(:ring_points, 20.0.mm.to_f, 10.0.mm.to_f, hh)
    tapered_cyl.entities.add_face(bot_ring.reverse)
    tapered_cyl.entities.add_face(top_ring)
    bot_ring.size.times do |idx|
      nxt = (idx + 1) % bot_ring.size
      tapered_cyl.entities.add_face([bot_ring[idx], bot_ring[nxt], top_ring[nxt], top_ring[idx]])
    end
    ComponentPlacer.send(:write_definition_metadata, tapered_cyl, cyl_spec)
    r5 = ComponentPlacer.build_into(Sketchup::Entities.new, model, [station], cyl_spec)
    refute_same tapered_cyl, r5[:group].entities.instances.first.definition
    model.definitions.remove(r5[:group].entities.instances.first.definition)
    model.definitions.remove(tapered_cyl)

    # 6. Defensiveness: empty face vertices, nil vertex, nil position, and NaN vertex coordinates reject safely
    [
      nil,
      Sketchup::Vertex.new(nil),
      Sketchup::Vertex.new(Geom::Point3d.new(Float::NAN, 0.0, 0.0))
    ].each do |bad_vertex|
      bad_def = model.definitions.add('PA_Box_80.00x80.00x1000.00')
      ComponentPlacer.send(:build_box, bad_def.entities, 80.0.mm.to_f, 80.0.mm.to_f, 1000.0.mm.to_f)
      ComponentPlacer.send(:write_definition_metadata, bad_def, box_spec)
      bad_def.entities.faces.first.vertices[0] = bad_vertex
      refute ComponentPlacer.send(:reusable_definition?, bad_def, box_spec)
      model.definitions.remove(bad_def)
    end

    # 7. Reversed normals (cap, side, or all faces) on box & cylinder must NOT be reused
    [
      [box_spec, :build_box, 80.0, 80.0, 1000.0, 'PA_Box_80.00x80.00x1000.00'],
      [cyl_spec, :build_cylinder, 80.0, 40.0, 1000.0, 'PA_Cyl_80.00x40.00x1000.00']
    ].each do |spec_item, builder_method, w_mm, d_mm, h_mm, base_name|
      %i[cap side all].each do |mode|
        flipped_def = model.definitions.add(base_name)
        ComponentPlacer.send(builder_method, flipped_def.entities, w_mm.mm.to_f, d_mm.mm.to_f, h_mm.mm.to_f)
        ComponentPlacer.send(:write_definition_metadata, flipped_def, spec_item)

        good_def = model.definitions.add("#{base_name}_1")
        ComponentPlacer.send(builder_method, good_def.entities, w_mm.mm.to_f, d_mm.mm.to_f, h_mm.mm.to_f)
        ComponentPlacer.send(:write_definition_metadata, good_def, spec_item)

        faces = flipped_def.entities.faces
        case mode
        when :cap
          faces.find { |f| f.normal.z.abs > 0.9 }.reverse!
        when :side
          faces.find { |f| f.normal.z.abs < 0.1 }.reverse!
        when :all
          faces.each(&:reverse!)
        end

        res_flip = ComponentPlacer.build_into(Sketchup::Entities.new, model, [station], spec_item)
        assert_same good_def, res_flip[:group].entities.instances.first.definition,
                    "Expected #{base_name} with reversed #{mode} normal(s) to fall back to valid _1"
        model.definitions.remove(flipped_def)
        model.definitions.remove(good_def)
      end
    end

    empty_face_def = model.definitions.add('PA_Box_80.00x80.00x1000.00')
    ComponentPlacer.send(:build_box, empty_face_def.entities, 80.0.mm.to_f, 80.0.mm.to_f, 1000.0.mm.to_f)
    ComponentPlacer.send(:write_definition_metadata, empty_face_def, box_spec)
    empty_face_def.entities.faces.first.vertices.clear
    refute ComponentPlacer.send(:reusable_definition?, empty_face_def, box_spec)
    model.definitions.remove(empty_face_def)

    assert_no_side_effects(model)
  end

  def test_parametric_reuse_ignores_non_canonical_suffixes_and_picks_smallest_deterministically
    spec = ComponentMemberSpec.new(
      member_name: 'PostCanonical',
      source_type: 'parametric_box',
      width_mm: 50.0,
      depth_mm: 50.0,
      height_mm: 800.0
    )
    base = 'PA_Box_50.00x50.00x800.00'

    [
      %w[_0 _01 _10 _2 _1],
      %w[_10 _01 _2 _0],
      %w[_2 _10 _0 _01]
    ].each do |order|
      model = Sketchup::Model.new
      order.each do |suffix|
        defn = Sketchup::ComponentDefinition.new("#{base}#{suffix}")
        ComponentPlacer.send(:build_box, defn.entities, 50.0.mm.to_f, 50.0.mm.to_f, 800.0.mm.to_f)
        ComponentPlacer.send(:write_definition_metadata, defn, spec)
        model.definitions.register(defn)
      end

      res = ComponentPlacer.build_into(Sketchup::Entities.new, model, [station], spec)
      expected = order.include?('_1') ? "#{base}_1" : "#{base}_2"
      assert_equal expected, res[:definition_name]
    end

    # Only _0 and _01 present -> neither is canonical, so base definition is created fresh
    model_non_canon = Sketchup::Model.new
    %w[_0 _01].each do |suffix|
      defn = Sketchup::ComponentDefinition.new("#{base}#{suffix}")
      ComponentPlacer.send(:build_box, defn.entities, 50.0.mm.to_f, 50.0.mm.to_f, 800.0.mm.to_f)
      ComponentPlacer.send(:write_definition_metadata, defn, spec)
      model_non_canon.definitions.register(defn)
    end
    res_fresh = ComponentPlacer.build_into(Sketchup::Entities.new, model_non_canon, [station], spec)
    assert_equal base, res_fresh[:definition_name]
    assert_no_side_effects(model_non_canon)
  end
end
