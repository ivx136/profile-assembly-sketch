# frozen_string_literal: true

require 'minitest/autorun'
require 'json'

src_root = File.expand_path('../../src', __dir__)
$LOAD_PATH.unshift(src_root) unless $LOAD_PATH.include?(src_root)

# ---------------------------------------------------------------------------
# Guarded compatibility shims for the one-process Ruby-only CI environment.
# Only missing constants/methods are added; existing stubs from other test
# files are never overwritten destructively.
# ---------------------------------------------------------------------------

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

unless Numeric.method_defined?(:to_mm)
  class Numeric
    def to_mm
      self * 25.4
    end
  end
end

unless Numeric.method_defined?(:degrees)
  class Numeric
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

      def self.linear_combination(weight1, vector1, weight2, vector2)
        new(
          (weight1 * vector1.x) + (weight2 * vector2.x),
          (weight1 * vector1.y) + (weight2 * vector2.y),
          (weight1 * vector1.z) + (weight2 * vector2.z)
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

      def +(other)
        Point3d.new(@x + other.x, @y + other.y, @z + other.z)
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
        rotate = lambda do |v|
          Vector3d.new(
            (rot[0][0] * v.x) + (rot[0][1] * v.y) + (rot[0][2] * v.z),
            (rot[1][0] * v.x) + (rot[1][1] * v.y) + (rot[1][2] * v.z),
            (rot[2][0] * v.x) + (rot[2][1] * v.y) + (rot[2][2] * v.z)
          )
        end
        new(new_origin, rotate.call(X_AXIS), rotate.call(Y_AXIS), rotate.call(Z_AXIS))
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
end

module Geom
  class Vector3d
    unless method_defined?(:angle_between)
      def angle_between(other)
        a = normalize
        b = other.normalize
        cosine = (a.x * b.x) + (a.y * b.y) + (a.z * b.z)
        cosine = -1.0 if cosine < -1.0
        cosine = 1.0 if cosine > 1.0
        Math.acos(cosine)
      end
    end

    unless respond_to?(:linear_combination)
      def self.linear_combination(weight1, vector1, weight2, vector2)
        new(
          (weight1 * vector1.x) + (weight2 * vector2.x),
          (weight1 * vector1.y) + (weight2 * vector2.y),
          (weight1 * vector1.z) + (weight2 * vector2.z)
        )
      end
    end
  end

  class Point3d
    unless method_defined?(:+)
      def +(other)
        Point3d.new(@x + other.x, @y + other.y, @z + other.z)
      end
    end
  end

  unless respond_to?(:intersect_line_plane)
    def self.intersect_line_plane(line, plane)
      return nil unless line.is_a?(Array) && line.size == 2 && plane.is_a?(Array) && plane.size == 2

      line_point, line_direction = line
      plane_point, plane_normal = plane
      denominator = line_direction.dot(plane_normal)
      return nil if denominator.abs <= 1.0e-12

      t = (plane_point - line_point).dot(plane_normal) / denominator
      return nil unless t.finite?

      line_point + (line_direction * t)
    end
  end
end

X_AXIS = Geom::Vector3d.new(1, 0, 0) unless defined?(X_AXIS)
Y_AXIS = Geom::Vector3d.new(0, 1, 0) unless defined?(Y_AXIS)
Z_AXIS = Geom::Vector3d.new(0, 0, 1) unless defined?(Z_AXIS)

unless defined?(Sketchup)
  module Sketchup; end
end

unless Sketchup.respond_to?(:require)
  module Sketchup
    def self.require(path)
      Kernel.require(path)
    end
  end
end

module Sketchup
  Vertex = Class.new unless const_defined?(:Vertex, false)
  Edge = Class.new unless const_defined?(:Edge, false)
  Face = Class.new unless const_defined?(:Face, false)
  Entities = Class.new unless const_defined?(:Entities, false)
  ComponentDefinition = Class.new unless const_defined?(:ComponentDefinition, false)
  ComponentInstance = Class.new unless const_defined?(:ComponentInstance, false)
  Material = Class.new unless const_defined?(:Material, false)
  Materials = Class.new unless const_defined?(:Materials, false)
  Layer = Class.new unless const_defined?(:Layer, false)
  Layers = Class.new unless const_defined?(:Layers, false)
  DefinitionList = Class.new unless const_defined?(:DefinitionList, false)
  # Deliberately avoid defining #definitions on the base Model stub so that
  # component_placer_test.rb still installs its complete Sketchup stub set
  # when our file runs first in ascending order.
  Model = Class.new unless const_defined?(:Model, false)
end

unless Sketchup.const_defined?(:Group, false)
  module Sketchup
    class Group
      attr_accessor :name, :material, :layer, :transformation
      attr_reader :dictionaries

      def initialize(valid: true)
        @valid = valid
        @dictionaries = {}
        @entities = nil
        @name = ''
        @material = nil
        @layer = nil
        @transformation = nil
        @erased = false
      end

      def valid?
        @valid
      end

      def entities
        @entities ||= Sketchup::Entities.new
      end

      def attribute_dictionary(name, create = false)
        return @dictionaries[name] if @dictionaries.key?(name)
        return nil unless create

        @dictionaries[name] = {}
      end

      def erase!
        @erased = true
        @valid = false
        self
      end

      def erased?
        @erased
      end
    end
  end
end

module Sketchup
  class Group
    unless method_defined?(:name)
      def name
        @name
      end
    end

    unless method_defined?(:name=)
      def name=(value)
        @name = value
      end
    end

    unless method_defined?(:material)
      def material
        @material
      end
    end

    unless method_defined?(:material=)
      def material=(value)
        @material = value
      end
    end

    unless method_defined?(:layer)
      def layer
        @layer
      end
    end

    unless method_defined?(:layer=)
      def layer=(value)
        @layer = value
      end
    end

    unless method_defined?(:entities)
      def entities
        @entities ||= Sketchup::Entities.new
      end
    end

    unless method_defined?(:transformation)
      def transformation
        @transformation ||= Geom::Transformation.axes(
          Geom::Point3d.new(0.0, 0.0, 0.0), X_AXIS, Y_AXIS, Z_AXIS
        )
      end
    end

    unless method_defined?(:transformation=)
      def transformation=(value)
        @transformation = value
      end
    end

    unless method_defined?(:dictionaries)
      def dictionaries
        @dictionaries ||= {}
      end
    end

    unless method_defined?(:attribute_dictionary)
      def attribute_dictionary(name, create = false)
        @dictionaries ||= {}
        return @dictionaries[name] if @dictionaries.key?(name)
        return nil unless create

        @dictionaries[name] = {}
      end
    end

    unless method_defined?(:erase!)
      def erase!
        @erased = true
        @valid = false
        self
      end
    end

    unless method_defined?(:erased?)
      def erased?
        @erased == true
      end
    end

    unless method_defined?(:valid?)
      def valid?
        @valid != false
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
require 'dev_profile_assembly/core/geometry/span_builder'
require 'dev_profile_assembly/core/builder'
require 'dev_profile_assembly/core/assembly_builder'

class AssemblyBuilderTest < Minitest::Test
  Core = DevName::ProfileAssembly::Core
  Geometry = Core::Geometry
  Schema = Core::Schema

  AssemblyBuilder = Core::AssemblyBuilder
  AssemblySpec = Schema::AssemblySpec
  ProfileSpec = Schema::ProfileSpec
  AttributeStore = Schema::AttributeStore
  ProfileMemberSpec = Schema::ProfileMemberSpec
  ComponentMemberSpec = Schema::ComponentMemberSpec
  SpanMemberSpec = Schema::SpanMemberSpec

  PathData = Geometry::PathData
  PathExtractor = Geometry::PathExtractor
  PathSampler = Geometry::PathSampler
  MiterSweep = Geometry::MiterSweep
  GeometryError = Geometry::GeometryError
  PathError = Geometry::PathError
  ValidationError = AssemblySpec::ValidationError
  M1Builder = Core::Builder

  BUILD_OPERATION = 'Profile Assembly: Build Assembly'
  REBUILD_OPERATION = 'Profile Assembly: Rebuild Assembly'
  PRESETS = %w[simple_railing fence_panel curb_guardrail].freeze

  class FailurePlan
    attr_accessor :fail_face_on_call
    attr_reader :face_calls

    def initialize
      reset!
    end

    def reset!
      @face_calls = 0
      @fail_face_on_call = nil
    end

    def allow_face?
      @face_calls += 1
      @fail_face_on_call.nil? || @face_calls != @fail_face_on_call
    end
  end

  class TestVertex < Sketchup::Vertex
    attr_reader :position

    def initialize(position)
      @position = position
    end

    def valid?
      !@position.nil?
    end
  end

  class TestEdge < Sketchup::Edge
    attr_reader :vertices, :faces
    attr_accessor :soft, :smooth

    def initialize(vertex_a, vertex_b)
      @vertices = [vertex_a, vertex_b]
      @faces = []
      @soft = false
      @smooth = false
    end

    def start
      @vertices[0]
    end

    define_method(:end) { @vertices[1] }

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

  class TestFace < Sketchup::Face
    attr_reader :vertices, :edges, :normal

    def initialize(vertices, normal)
      @vertices = vertices
      @edges = []
      @normal = normal
    end

    def valid?
      @normal.is_a?(Geom::Vector3d) && @normal.valid?
    end

    def reverse!
      @normal = @normal.reverse
      self
    end

    def add_edge(edge)
      @edges << edge
    end
  end

  class TestEntities < Sketchup::Entities
    include Enumerable

    attr_reader :faces, :edges, :groups, :instances
    attr_accessor :clear_behavior

    def initialize(failure_plan = nil, model: nil)
      @failure_plan = failure_plan
      @model = model
      @clear_behavior = :clear
      @faces = []
      @edges = []
      @groups = []
      @instances = []
      @vertices = {}
      @edge_map = {}
    end

    def each
      return enum_for(:each) unless block_given?

      @faces.each { |face| yield face }
      @edges.each { |edge| yield edge }
      @instances.each { |instance| yield instance }
      @groups.each { |group| yield group }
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
      return nil if @failure_plan && !@failure_plan.allow_face?

      coordinates = rest.empty? ? points : [points, *rest]
      return nil unless coordinates.is_a?(Array) && coordinates.size >= 3

      vertices = coordinates.map { |point| vertex_for(point) }
      return nil if vertices.map(&:object_id).uniq.size < 3

      normal = polygon_normal(vertices)
      return nil unless normal.valid?

      face = TestFace.new(vertices, normal)
      vertices.each_with_index do |vertex, index|
        following = vertices[(index + 1) % vertices.size]
        edge = edge_for(vertex, following)
        edge.attach_face(face)
        face.add_edge(edge)
      end
      @faces << face
      face
    end

    def add_group
      group = TestGroup.new(
        entities: TestEntities.new(@failure_plan, model: @model),
        model: @model
      )
      @groups << group
      group
    end

    def add_instance(definition, transform)
      instance = TestComponentInstance.new(definition, transform)
      @instances << instance
      instance
    end

    def clear!
      return false if @clear_behavior == :fail
      return self if @clear_behavior == :residual

      @faces.clear
      @edges.clear
      @groups.clear
      @instances.clear
      @vertices.clear
      @edge_map.clear
      self
    end

    def erase_entities(entities)
      Array(entities).each do |entity|
        @faces.delete_if { |item| item.equal?(entity) }
        @edges.delete_if { |item| item.equal?(entity) }
        @groups.delete_if { |item| item.equal?(entity) }
        @instances.delete_if { |item| item.equal?(entity) }
      end
      self
    end

    def snapshot_state
      {
        faces: @faces.dup,
        edges: @edges.dup,
        groups: @groups.dup,
        instances: @instances.dup,
        vertices: @vertices.dup,
        edge_map: @edge_map.dup,
        group_states: @groups.map do |group|
          [group, group.respond_to?(:snapshot_state) ? group.snapshot_state : nil]
        end
      }
    end

    def restore_state(state)
      @faces = state[:faces]
      @edges = state[:edges]
      @groups = state[:groups]
      @instances = state[:instances]
      @vertices = state[:vertices]
      @edge_map = state[:edge_map]
      (state[:group_states] || []).each do |group, group_state|
        next if group_state.nil? || !group.respond_to?(:restore_state)

        group.restore_state(group_state)
      end
    end

    private

    def vertex_for(point)
      key = [point.x, point.y, point.z].map { |value| value.to_f.round(9) }
      @vertices[key] ||= TestVertex.new(point)
    end

    def edge_for(vertex_a, vertex_b)
      key = [vertex_a.object_id, vertex_b.object_id].sort
      @edge_map[key] ||= begin
        edge = TestEdge.new(vertex_a, vertex_b)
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

  class TestGroup < Sketchup::Group
    attr_accessor :name, :material, :layer, :transformation
    attr_reader :entities, :dictionaries, :model

    def initialize(valid: true, entities: nil, model: nil)
      @valid = valid
      @model = model
      @entities = entities || TestEntities.new
      @dictionaries = {}
      @name = ''
      @material = nil
      @layer = nil
      @transformation = nil
      @erased = false
    end

    def valid?
      @valid && !@erased
    end

    def invalidate!
      @valid = false
    end

    def attribute_dictionary(name, create = false)
      return @dictionaries[name] if @dictionaries.key?(name)
      return nil unless create

      @dictionaries[name] = {}
    end

    def erase!
      @erased = true
      @valid = false
      self
    end

    def erased?
      @erased
    end

    def snapshot_state
      {
        name: @name,
        material: @material,
        layer: @layer,
        transformation: @transformation,
        dictionaries: deep_copy_value(@dictionaries)
      }
    end

    def restore_state(state)
      @name = state[:name]
      @material = state[:material]
      @layer = state[:layer]
      @transformation = state[:transformation]
      @dictionaries = deep_copy_value(state[:dictionaries])
    end

    private

    def deep_copy_value(value)
      case value
      when Hash
        value.each_with_object({}) { |(key, item), copy| copy[key] = deep_copy_value(item) }
      when Array
        value.map { |item| deep_copy_value(item) }
      when String
        value.dup
      else
        value
      end
    end
  end

  class TestComponentDefinition < Sketchup::ComponentDefinition
    attr_reader :name, :entities, :dictionaries

    def initialize(name, valid: true, group: false, image: false, entities: nil)
      @name = name
      @entities = entities || TestEntities.new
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

  class TestComponentInstance < Sketchup::ComponentInstance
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

  class TestMaterial < Sketchup::Material
    attr_reader :name

    def initialize(name)
      @name = name
    end

    def valid?
      true
    end
  end

  class TestMaterials < Sketchup::Materials
    def initialize
      @items = {}
    end

    def [](name)
      @items[name.to_s]
    end

    def add(name)
      key = name.to_s
      @items[key] ||= TestMaterial.new(key)
    end

    def size
      @items.size
    end

    def snapshot_state
      @items.dup
    end

    def restore_state(state)
      @items = state
    end
  end

  class TestLayer < Sketchup::Layer
    attr_reader :name

    def initialize(name)
      @name = name
    end

    def valid?
      true
    end
  end

  class TestLayers < Sketchup::Layers
    attr_reader :add_calls, :default_layer

    def initialize
      @items = {}
      @add_calls = []
      @default_layer = TestLayer.new('Layer0')
    end

    def [](key)
      return @default_layer if key == 0

      @items[key.to_s]
    end

    def add(name)
      key = name.to_s
      @add_calls << key
      @items[key] ||= TestLayer.new(key)
    end

    def size
      @items.size
    end

    def snapshot_state
      { items: @items.dup, add_calls: @add_calls.dup }
    end

    def restore_state(state)
      @items = state[:items]
      @add_calls = state[:add_calls]
    end
  end

  class TestDefinitionList < Sketchup::DefinitionList
    include Enumerable

    attr_reader :purge_calls

    def initialize(failure_plan = nil)
      @items = []
      @by_name = {}
      @purge_calls = 0
      @failure_plan = failure_plan
    end

    def each
      return enum_for(:each) unless block_given?

      @items.each { |definition| yield definition }
      self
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
      definition = TestComponentDefinition.new(final_name, entities: TestEntities.new(@failure_plan))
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

    def snapshot_state
      { items: @items.dup, by_name: @by_name.dup, purge_calls: @purge_calls }
    end

    def restore_state(state)
      @items = state[:items]
      @by_name = state[:by_name]
      @purge_calls = state[:purge_calls]
    end
  end

  class TestSelection
    def initialize(edges = [])
      @edges = edges
    end

    def to_a
      @edges.dup
    end
  end

  class TestModel < Sketchup::Model
    attr_reader :active_entities, :definitions, :materials, :layers,
                :operation_calls, :operations, :failure_plan
    attr_accessor :selection, :fail_start_operation, :fail_commit_operation

    def initialize
      @failure_plan = FailurePlan.new
      @active_entities = TestEntities.new(@failure_plan, model: self)
      @definitions = TestDefinitionList.new(@failure_plan)
      @materials = TestMaterials.new
      @layers = TestLayers.new
      @selection = TestSelection.new
      @operation_calls = { start: 0, commit: 0, abort: 0 }
      @operations = []
      @operation_stack = []
      @fail_start_operation = false
      @fail_commit_operation = false
    end

    def start_operation(name, disable_ui = false)
      @operation_calls[:start] += 1
      @operations << { type: :start, name: name, disable_ui: disable_ui }
      return false if @fail_start_operation

      @operation_stack << capture_model_state
      true
    end

    def commit_operation
      @operation_calls[:commit] += 1
      @operations << { type: :commit }
      return false if @fail_commit_operation

      @operation_stack.pop
      true
    end

    def abort_operation
      @operation_calls[:abort] += 1
      @operations << { type: :abort }
      state = @operation_stack.pop
      restore_model_state(state) if state
      true
    end

    def reset_operations!
      @operation_calls = { start: 0, commit: 0, abort: 0 }
      @operations = []
    end

    private

    def capture_model_state
      {
        entity_states: snapshot_entity_tree(@active_entities),
        definitions: @definitions.snapshot_state,
        materials: @materials.snapshot_state,
        layers: @layers.snapshot_state
      }
    end

    def restore_model_state(state)
      state[:entity_states].each { |entities, entity_state| entities.restore_state(entity_state) }
      @definitions.restore_state(state[:definitions])
      @materials.restore_state(state[:materials])
      @layers.restore_state(state[:layers])
    end

    def snapshot_entity_tree(root_entities)
      states = {}
      queue = [root_entities]
      until queue.empty?
        current = queue.shift
        states[current] = current.snapshot_state
        current.groups.each do |group|
          child_entities = group.respond_to?(:entities) ? group.entities : nil
          queue << child_entities if child_entities.respond_to?(:snapshot_state)
        end
      end
      states
    end
  end

  def test_build_from_edges_all_presets_and_path_types
    PRESETS.each do |preset_name|
      path_cases.each do |path_key, path_case|
        spec = AssemblySpec.preset(preset_name)
        spec_before = spec.to_h
        model = TestModel.new
        edges = edges_for(path_case[:points], closed: path_case[:closed])

        result = AssemblyBuilder.build_from_edges(model, edges, spec)

        assert_build_result(
          model, result, spec, path_case[:points], closed: path_case[:closed],
          label: "#{preset_name}/#{path_key}"
        )
        assert_equal spec_before, spec.to_h,
                     "#{preset_name}/#{path_key}: assembly spec was mutated"
      end
    end
  end

  def test_build_from_selection_all_presets_and_path_types
    PRESETS.each do |preset_name|
      path_cases.each do |path_key, path_case|
        spec = AssemblySpec.preset(preset_name)
        spec_before = spec.to_h
        model = TestModel.new
        edges = edges_for(path_case[:points], closed: path_case[:closed])
        model.selection = TestSelection.new(edges)

        result = AssemblyBuilder.build_from_selection(model, spec)

        assert_build_result(
          model, result, spec, path_case[:points], closed: path_case[:closed],
          label: "selection-#{preset_name}/#{path_key}"
        )
        assert_equal spec_before, spec.to_h,
                     "selection-#{preset_name}/#{path_key}: assembly spec was mutated"
      end
    end
  end

  def test_build_from_path_direct_success
    spec = AssemblySpec.preset('fence_panel')
    points = [[0.0, 0.0, 0.0], [1800.0, 0.0, 0.0], [1800.0, 900.0, 0.0]]
    model = TestModel.new
    path = path_data_for(points, closed: false)

    result = AssemblyBuilder.build_from_path(model, path, spec)

    assert_build_result(
      model, result, spec, points, closed: false, label: 'direct-path'
    )
  end

  def test_profile_offsets_setbacks_and_property_fallbacks_do_not_mutate_original
    model = TestModel.new
    model.materials.add('Steel')
    model.materials.add('CustomSteel')
    base_profile = ProfileSpec.new(
      profile_name: 'Offset Rail',
      preset: 'rect',
      width_mm: 50.0,
      height_mm: 30.0,
      offset_x_mm: 10.0,
      offset_y_mm: 5.0,
      material_name: '',
      tag_name: '',
      soften_angle_deg: 5.0
    )
    override_profile = ProfileSpec.new(
      profile_name: 'Override Rail',
      preset: 'rect',
      width_mm: 40.0,
      height_mm: 20.0,
      offset_x_mm: -2.0,
      offset_y_mm: 3.0,
      material_name: 'CustomSteel',
      tag_name: 'CustomTag',
      soften_angle_deg: 7.0
    )
    spec = AssemblySpec.new(
      assembly_name: 'Offset Assembly',
      material_name: 'Steel',
      tag_name: 'AssemblyTag',
      soften_angle_deg: 35.0,
      profile_members: [
        ProfileMemberSpec.new(
          member_name: 'Fallen Back',
          profile_spec: base_profile,
          start_setback_mm: 200.0,
          end_setback_mm: 300.0,
          lateral_offset_mm: 25.0,
          vertical_offset_mm: 40.0
        ),
        ProfileMemberSpec.new(
          member_name: 'Overridden',
          profile_spec: override_profile,
          lateral_offset_mm: 5.0,
          vertical_offset_mm: 11.0
        )
      ]
    )
    spec_before = spec.to_h
    points = [[0.0, 0.0, 0.0], [3000.0, 0.0, 0.0]]
    edges = edges_for(points, closed: false)

    calls = nil
    result = capture_miter_sweeps do |captured|
      calls = captured
      AssemblyBuilder.build_from_edges(model, edges, spec)
    end

    assert_equal 2, calls.size
    assert_equal spec_before, spec.to_h, 'Assembly spec must not be mutated by preflight offsets'

    first_args, first_kwargs = calls[0]
    first_path = first_args[2]
    first_profile = first_args[3]
    assert_same result[:group].entities, first_args[0]
    assert_same model, first_args[1]
    refute first_path.closed
    assert_equal 2, first_path.points.size
    assert_in_delta 200.0, first_path.points.first.x.to_mm, 1.0e-4
    assert_in_delta 2700.0, first_path.points.last.x.to_mm, 1.0e-4
    assert_in_delta 35.0, first_profile.offset_x_mm, 1.0e-9
    assert_in_delta 45.0, first_profile.offset_y_mm, 1.0e-9
    assert_equal 'Steel', first_profile.material_name
    assert_equal 'AssemblyTag', first_profile.tag_name
    assert_in_delta 35.0, first_profile.soften_angle_deg, 1.0e-9
    assert_equal false, first_kwargs[:save_metadata]

    second_args, second_kwargs = calls[1]
    second_path = second_args[2]
    second_profile = second_args[3]
    assert_equal 2, second_path.points.size
    assert_in_delta 0.0, second_path.points.first.x.to_mm, 1.0e-4
    assert_in_delta 3000.0, second_path.points.last.x.to_mm, 1.0e-4
    assert_in_delta 3.0, second_profile.offset_x_mm, 1.0e-9
    assert_in_delta 14.0, second_profile.offset_y_mm, 1.0e-9
    assert_equal 'CustomSteel', second_profile.material_name
    assert_equal 'CustomTag', second_profile.tag_name
    assert_in_delta 35.0, second_profile.soften_angle_deg, 1.0e-9
    assert_equal false, second_kwargs[:save_metadata]

    assert_equal 2, result[:profile_count]
    assert_equal 'Assembly: Offset Assembly', result[:group].name
    assert_equal 'Steel', result[:group].material.name
    assert_equal 'AssemblyTag', result[:group].layer.name
    assert_equal spec_before, AssemblySpec.from_json(
      result[:group].attribute_dictionary(AttributeStore::DICTIONARY_NAME)['assembly_json']
    ).to_h
    assert_equal 0, model.definitions.purge_calls
  end

  def test_span_source_component_member_wires_stations_into_intervals
    spec = AssemblySpec.new(
      assembly_name: 'Wiring Assembly',
      component_members: [
        ComponentMemberSpec.new(
          member_name: 'Post',
          source_type: 'parametric_box',
          width_mm: 60.0,
          depth_mm: 60.0,
          height_mm: 1000.0,
          spacing_mode: 'fixed_spacing',
          spacing_mm: 1000.0
        )
      ],
      span_members: [
        SpanMemberSpec.new(
          member_name: 'Infill',
          span_type: 'panel',
          source_component_member: 'Post',
          width_mm: 20.0,
          height_mm: 600.0,
          clear_gap_mm: 50.0,
          vertical_offset_mm: 0.0
        )
      ]
    )
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]]
    model = TestModel.new
    edges = edges_for(points, closed: false)

    result = AssemblyBuilder.build_from_edges(model, edges, spec)

    assert_equal 3, result[:component_count]
    assert_equal 2, result[:span_count]
    assert_equal 12, result[:face_count]
    assert_equal result[:face_count], total_faces(result[:group].entities)
    assert_equal 0, result[:profile_count]
    assert_single_transaction(model, BUILD_OPERATION)
  end

  def test_disabled_members_are_skipped_without_preflight_side_effects
    spec = AssemblySpec.new(
      assembly_name: 'Skip Disabled',
      profile_members: [
        ProfileMemberSpec.new(member_name: 'Rail', enabled: true),
        ProfileMemberSpec.new(member_name: 'Disabled Rail', enabled: false)
      ],
      component_members: [
        ComponentMemberSpec.new(
          member_name: 'Ghost Post',
          enabled: false,
          source_type: 'definition',
          definition_name: 'DoesNotExist'
        )
      ],
      span_members: [
        SpanMemberSpec.new(
          member_name: 'Ghost Span',
          enabled: false,
          span_type: 'panel',
          source_component_member: 'Ghost Post'
        )
      ]
    )
    model = TestModel.new
    edges = edges_for([[0.0, 0.0, 0.0], [1500.0, 0.0, 0.0]], closed: false)

    result = AssemblyBuilder.build_from_edges(model, edges, spec)

    assert_equal 1, result[:profile_count]
    assert_equal 0, result[:component_count]
    assert_equal 0, result[:span_count]
    assert_equal result[:face_count], total_faces(result[:group].entities)
    assert_equal 1, result[:group].entities.groups.size
    assert_empty result[:group].entities.groups.flat_map { |group| group.entities.instances }
    assert_equal 0, model.definitions.size
    assert_empty model.layers.add_calls
    assert_single_transaction(model, BUILD_OPERATION)
    metadata = AttributeStore.load_assembly(result[:group])
    refute_nil metadata
    assert_equal spec.to_h, metadata[:assembly_spec].to_h
  end

  def test_assembly_material_and_tag_apply_safely_to_root_and_members
    model = TestModel.new
    model.materials.add('Oak')
    spec = AssemblySpec.new(
      assembly_name: 'Property Assembly',
      material_name: 'Oak',
      tag_name: 'AssemblyTag',
      profile_members: [ProfileMemberSpec.new(member_name: 'Rail')],
      component_members: [
        ComponentMemberSpec.new(member_name: 'Post', source_type: 'parametric_box')
      ],
      span_members: [
        SpanMemberSpec.new(member_name: 'Panel', span_type: 'panel', source_component_member: 'Post')
      ]
    )
    result = AssemblyBuilder.build_from_edges(
      model, edges_for([[0.0, 0.0, 0.0], [1800.0, 0.0, 0.0]], closed: false), spec
    )

    root = result[:group]
    assert_equal 'Assembly: Property Assembly', root.name
    assert_equal 'Oak', root.material.name
    assert_equal 'AssemblyTag', root.layer.name
    refute_empty root.entities.groups
    root.entities.groups.each do |group|
      assert_equal 'Oak', group.material&.name,
                   "Expected member group #{group.name} to inherit Oak material"
      assert_equal 'AssemblyTag', group.layer&.name,
                   "Expected member group #{group.name} to inherit AssemblyTag"
    end
    assert_includes model.layers.add_calls, 'AssemblyTag'

    missing_model = TestModel.new
    missing_spec = AssemblySpec.new(
      assembly_name: 'Missing Material Assembly',
      material_name: 'DoesNotExist',
      tag_name: '',
      profile_members: [ProfileMemberSpec.new(member_name: 'Rail')]
    )
    missing_result = AssemblyBuilder.build_from_edges(
      missing_model, edges_for([[0.0, 0.0, 0.0], [1200.0, 0.0, 0.0]], closed: false), missing_spec
    )
    missing_root = missing_result[:group]
    assert_nil missing_root.material
    assert_equal missing_model.layers.default_layer, missing_root.layer
    assert_empty missing_model.layers.add_calls
    assert_single_transaction(missing_model, BUILD_OPERATION)
  end

  def test_rebuild_group_preserves_identity_and_transformation_and_updates_metadata
    model = TestModel.new
    model.materials.add('Oak')
    initial_spec = AssemblySpec.preset('simple_railing')
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0], [2000.0, 1500.0, 0.0]]
    initial_result = AssemblyBuilder.build_from_edges(
      model, edges_for(points, closed: false), initial_spec
    )
    root = initial_result[:group]
    custom_transform = Geom::Transformation.axes(
      Geom::Point3d.new(1234.0.mm.to_f, 567.0.mm.to_f, 89.0.mm.to_f), X_AXIS, Y_AXIS, Z_AXIS
    )
    root.transformation = custom_transform
    entities_object = root.entities
    old_groups = root.entities.groups.dup
    model.reset_operations!

    new_spec = AssemblySpec.from_hash(
      AssemblySpec.preset('curb_guardrail').to_h.merge(
        'assembly_name' => 'Curb Rebuilt',
        'material_name' => 'Oak',
        'tag_name' => 'CurbTag'
      )
    )

    result = AssemblyBuilder.rebuild_group(model, root, new_spec)

    assert_same root, result[:group]
    assert_same custom_transform, root.transformation
    assert_same entities_object, root.entities
    assert_equal [root], model.active_entities.groups
    assert_single_transaction(model, REBUILD_OPERATION)
    refute_empty old_groups
    old_groups.each do |old_group|
      assert old_groups.none? { |item| item.equal?(old_group) && root.entities.groups.any? { |g| g.equal?(item) } },
             'Old child groups must be cleared before rebuilding'
    end

    expected = expected_counts(new_spec, path_data_for(points, closed: false))
    assert_equal expected[:profile_count], result[:profile_count]
    assert_equal 2, result[:profile_count]
    assert_equal expected[:component_count], result[:component_count]
    assert_equal 0, result[:span_count]
    assert_equal result[:face_count], total_faces(root.entities)
    assert_equal expected[:component_count], total_instances(root.entities)
    assert_equal 3, root.entities.groups.size
    assert_equal 'Assembly: Curb Rebuilt', root.name
    assert_equal 'Oak', root.material.name
    assert_equal 'CurbTag', root.layer.name
    assert_equal 0, model.definitions.purge_calls

    loaded = AttributeStore.load_assembly(root)
    refute_nil loaded
    assert_equal '2.0', loaded[:schema_version]
    assert_equal 'assembly', loaded[:kind]
    assert_equal new_spec.to_h, loaded[:assembly_spec].to_h
    refute loaded[:closed]
    assert_path_points_close(points, loaded[:path_points_mm])

    # Rebuild without an explicit spec reuses metadata from the group.
    model.reset_operations!
    old_groups = root.entities.groups.dup
    result_again = AssemblyBuilder.rebuild_group(model, root)

    assert_same root, result_again[:group]
    assert_same custom_transform, root.transformation
    assert_same entities_object, root.entities
    assert_single_transaction(model, REBUILD_OPERATION)
    old_groups.each do |old_group|
      assert root.entities.groups.none? { |group| group.equal?(old_group) },
             'Old child groups must be cleared on metadata-only rebuild'
    end
    assert_equal 2, result_again[:profile_count]
    assert_equal expected[:component_count], result_again[:component_count]
    assert_equal 0, result_again[:span_count]
    assert_equal result_again[:face_count], total_faces(root.entities)
    assert_equal 'Assembly: Curb Rebuilt', root.name
    assert_equal 'Oak', root.material.name
    assert_equal 'CurbTag', root.layer.name
    assert_equal new_spec.to_h, AttributeStore.load_assembly(root)[:assembly_spec].to_h
  end

  def test_rebuild_rejects_m1_non_assembly_invalid_group_and_invalid_spec_before_transaction
    model = TestModel.new
    edges = edges_for([[0.0, 0.0, 0.0], [1500.0, 0.0, 0.0]], closed: false)
    m1_group = M1Builder.build_from_edges(model, edges, ProfileSpec.new(profile_name: 'M1 Group'))[:group]
    model.reset_operations!
    m1_faces_before = m1_group.entities.faces.size
    m1_loaded_before = AttributeStore.load(m1_group)
    refute_nil m1_loaded_before

    error = assert_raises(GeometryError) do
      AssemblyBuilder.rebuild_group(model, m1_group, AssemblySpec.preset('simple_railing'))
    end
    assert_match(/metadata|assembly/i, error.message)
    assert_no_transaction(model)
    assert_equal m1_faces_before, m1_group.entities.faces.size
    assert_equal m1_loaded_before[:schema_version], AttributeStore.load(m1_group)[:schema_version]

    plain_group = model.active_entities.add_group
    model.reset_operations!
    assert_raises(GeometryError) { AssemblyBuilder.rebuild_group(model, plain_group) }
    assert_no_transaction(model)

    invalid_group = model.active_entities.add_group
    invalid_group.invalidate!
    model.reset_operations!
    assert_raises(GeometryError) { AssemblyBuilder.rebuild_group(model, invalid_group) }
    assert_no_transaction(model)

    model.reset_operations!
    assert_raises(GeometryError) { AssemblyBuilder.rebuild_group(model, Object.new) }
    assert_raises(GeometryError) { AssemblyBuilder.rebuild_group(model, nil) }
    assert_raises(GeometryError) { AssemblyBuilder.rebuild_group(Object.new, plain_group) }
    assert_no_transaction(model)

    valid_spec = AssemblySpec.preset('fence_panel')
    build_result = AssemblyBuilder.build_from_edges(model, edges, valid_spec)
    root = build_result[:group]
    root.transformation = Geom::Transformation.axes(
      Geom::Point3d.new(10.0.mm.to_f, 20.0.mm.to_f, 0.0), X_AXIS, Y_AXIS, Z_AXIS
    )
    transform_before = root.transformation
    groups_before = root.entities.groups.dup
    metadata_before = AttributeStore.load_assembly(root)
    model.reset_operations!

    assert_raises(ValidationError) { AssemblyBuilder.rebuild_group(model, root, Object.new) }
    assert_raises(ValidationError) { AssemblyBuilder.rebuild_group(model, root, AssemblySpec.new) }
    assert_no_transaction(model)
    assert_same transform_before, root.transformation
    assert_equal groups_before, root.entities.groups
    assert_equal metadata_before[:assembly_spec].to_h, AttributeStore.load_assembly(root)[:assembly_spec].to_h
  end

  def test_fail_fast_invalid_model_spec_edges_and_path_before_transaction
    model = TestModel.new
    valid_spec = AssemblySpec.preset('simple_railing')
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]]
    edges = edges_for(points, closed: false)
    path = path_data_for(points, closed: false)

    assert_raises(GeometryError) { AssemblyBuilder.build_from_selection(Object.new, valid_spec) }
    assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(Object.new, edges, valid_spec) }
    assert_raises(GeometryError) { AssemblyBuilder.build_from_path(Object.new, path, valid_spec) }
    assert_no_transaction(model)

    assert_raises(ValidationError) { AssemblyBuilder.build_from_edges(model, edges, Object.new) }
    assert_raises(ValidationError) { AssemblyBuilder.build_from_edges(model, edges, nil) }
    assert_raises(ValidationError) { AssemblyBuilder.build_from_path(model, path, AssemblySpec.new) }
    assert_raises(ValidationError) do
      model.selection = TestSelection.new(edges)
      AssemblyBuilder.build_from_selection(model, AssemblySpec.new)
    end
    assert_no_transaction(model)

    assert_raises(PathError) { AssemblyBuilder.build_from_edges(model, [], valid_spec) }
    assert_raises(PathError) { AssemblyBuilder.build_from_edges(model, nil, valid_spec) }
    branch_center = TestVertex.new(point_mm(0.0, 0.0, 0.0))
    branch_edges = [
      TestEdge.new(branch_center, TestVertex.new(point_mm(1000.0, 0.0, 0.0))),
      TestEdge.new(branch_center, TestVertex.new(point_mm(0.0, 1000.0, 0.0))),
      TestEdge.new(branch_center, TestVertex.new(point_mm(0.0, 0.0, 1000.0)))
    ]
    assert_raises(PathError) { AssemblyBuilder.build_from_edges(model, branch_edges, valid_spec) }
    disconnected = [
      TestEdge.new(
        TestVertex.new(point_mm(0.0, 0.0, 0.0)), TestVertex.new(point_mm(1000.0, 0.0, 0.0))
      ),
      TestEdge.new(
        TestVertex.new(point_mm(2000.0, 0.0, 0.0)), TestVertex.new(point_mm(3000.0, 0.0, 0.0))
      )
    ]
    assert_raises(PathError) { AssemblyBuilder.build_from_edges(model, disconnected, valid_spec) }
    assert_no_transaction(model)

    assert_raises(GeometryError) { AssemblyBuilder.build_from_path(model, Object.new, valid_spec) }
    bad_path = PathData.new(
      points: [point_mm(0.0, 0.0, 0.0), point_mm(1000.0, 0.0, 0.0)],
      closed: false,
      segment_count: 2
    )
    assert_raises(GeometryError) { AssemblyBuilder.build_from_path(model, bad_path, valid_spec) }
    assert_no_transaction(model)
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size
  end

  def test_preflight_rejects_missing_and_invalid_definitions_and_dimensions_before_transaction
    model = TestModel.new
    points = [[0.0, 0.0, 0.0], [1500.0, 0.0, 0.0]]
    edges = edges_for(points, closed: false)

    missing_spec = AssemblySpec.new(
      assembly_name: 'Missing Def',
      component_members: [
        ComponentMemberSpec.new(member_name: 'Chair', source_type: 'definition', definition_name: 'Missing')
      ]
    )
    assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, edges, missing_spec) }
    assert_no_transaction(model)
    assert_empty model.active_entities.groups

    model.definitions.register(TestComponentDefinition.new('GroupLike', group: true))
    model.definitions.register(TestComponentDefinition.new('ImageLike', image: true))
    model.definitions.register(TestComponentDefinition.new('InvalidLike', valid: false))
    {
      'GroupLike' => 'GroupLike',
      'ImageLike' => 'ImageLike',
      'InvalidLike' => 'InvalidLike'
    }.each_key do |definition_name|
      spec = AssemblySpec.new(
        assembly_name: "Invalid Def #{definition_name}",
        component_members: [
          ComponentMemberSpec.new(member_name: 'Chair', source_type: 'definition',
                                  definition_name: definition_name)
        ]
      )
      assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, edges, spec) }
      assert_no_transaction(model)
      assert_empty model.active_entities.groups
    end

    valid_definition = model.definitions.register(TestComponentDefinition.new('Chair'))
    valid_spec = AssemblySpec.new(
      assembly_name: 'Valid Def',
      component_members: [
        ComponentMemberSpec.new(member_name: 'Chair', source_type: 'definition', definition_name: 'Chair')
      ]
    )
    result = AssemblyBuilder.build_from_edges(model, edges, valid_spec)
    assert_equal 'Chair', valid_definition.name
    assert_equal 2, result[:component_count]
    assert_equal 0, result[:profile_count]
    assert_equal 0, result[:span_count]
    assert_single_transaction(model, BUILD_OPERATION)

    definitions_before = model.definitions.size
    oversized_or_tiny_specs = [
      ComponentMemberSpec.new(source_type: 'parametric_box', width_mm: 0.01, depth_mm: 60.0, height_mm: 1000.0),
      ComponentMemberSpec.new(source_type: 'parametric_box', width_mm: 60.0, depth_mm: 0.01, height_mm: 1000.0),
      ComponentMemberSpec.new(source_type: 'parametric_box', width_mm: 60.0, depth_mm: 60.0, height_mm: 0.01),
      ComponentMemberSpec.new(source_type: 'parametric_cylinder', width_mm: 0.1, depth_mm: 0.1, height_mm: 1000.0)
    ]
    oversized_or_tiny_specs.each do |member|
      model.reset_operations!
      spec = AssemblySpec.new(assembly_name: 'Tiny Component', component_members: [member])
      assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, edges, spec) }
      assert_no_transaction(model)
      assert_equal definitions_before, model.definitions.size
    end
  end

  def test_profile_setback_preflight_errors_before_transaction
    model = TestModel.new
    straight_edges = edges_for([[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]], closed: false)
    too_long = AssemblySpec.new(
      assembly_name: 'Too Long Setback',
      profile_members: [
        ProfileMemberSpec.new(member_name: 'Rail', start_setback_mm: 5000.0, end_setback_mm: 100.0)
      ]
    )
    assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, straight_edges, too_long) }
    assert_no_transaction(model)

    loop_points = [[0.0, 0.0, 0.0], [3000.0, 0.0, 0.0], [3000.0, 2000.0, 0.0], [0.0, 2000.0, 0.0]]
    loop_edges = edges_for(loop_points, closed: true)
    loop_setback = AssemblySpec.new(
      assembly_name: 'Loop Setback',
      profile_members: [ProfileMemberSpec.new(member_name: 'Rail', start_setback_mm: 50.0)]
    )
    assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, loop_edges, loop_setback) }
    assert_no_transaction(model)
    assert_empty model.active_entities.groups
  end

  def test_failure_mid_transaction_aborts_once_and_rolls_back
    model = TestModel.new
    spec = AssemblySpec.preset('simple_railing')
    edges = edges_for([[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]], closed: false)
    model.failure_plan.fail_face_on_call = 2

    assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, edges, spec) }

    assert_equal 1, model.operation_calls[:start]
    assert_equal 0, model.operation_calls[:commit]
    assert_equal 1, model.operation_calls[:abort]
    assert_equal 0, model.definitions.purge_calls
    starts = model.operations.select { |operation| operation[:type] == :start }
    assert_equal [BUILD_OPERATION], starts.map { |operation| operation[:name] }
    assert_equal [true], starts.map { |operation| operation[:disable_ui] }
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size

    model.failure_plan.reset!
    model.reset_operations!
    result = AssemblyBuilder.build_from_edges(model, edges, spec)
    assert_equal '2.0', result[:schema_version]
    assert_single_transaction(model, BUILD_OPERATION)
    refute_nil AttributeStore.load_assembly(result[:group])
  end

  def test_zero_geometry_assembly_raises_and_aborts_once
    vertical_edges = edges_for([[0.0, 0.0, 0.0], [0.0, 0.0, 2000.0]], closed: false)
    vertical_spec = AssemblySpec.new(
      assembly_name: 'Vertical Panel',
      span_members: [
        SpanMemberSpec.new(member_name: 'Panel', span_type: 'panel', width_mm: 20.0,
                           height_mm: 800.0, vertical_offset_mm: 0.0, clear_gap_mm: 0.0)
      ]
    )
    model = TestModel.new
    error = assert_raises(GeometryError) do
      AssemblyBuilder.build_from_edges(model, vertical_edges, vertical_spec)
    end
    assert_match(/no geometry/i, error.message)
    assert_equal 1, model.operation_calls[:start]
    assert_equal 0, model.operation_calls[:commit]
    assert_equal 1, model.operation_calls[:abort]
    assert_equal 0, model.definitions.purge_calls
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size

    no_station_spec = AssemblySpec.new(
      assembly_name: 'No Stations',
      component_members: [
        ComponentMemberSpec.new(
          member_name: 'Ghost',
          source_type: 'parametric_box',
          spacing_mode: 'corners_only',
          place_at_start: false,
          place_at_end: false,
          place_at_corners: false
        )
      ]
    )
    model2 = TestModel.new
    horizontal_edges = edges_for([[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]], closed: false)
    error2 = assert_raises(GeometryError) do
      AssemblyBuilder.build_from_edges(model2, horizontal_edges, no_station_spec)
    end
    assert_match(/no geometry/i, error2.message)
    assert_equal 1, model2.operation_calls[:start]
    assert_equal 0, model2.operation_calls[:commit]
    assert_equal 1, model2.operation_calls[:abort]
    assert_equal 0, model2.definitions.purge_calls
    assert_empty model2.active_entities.groups
    assert_equal 0, model2.definitions.size
  end

  def test_rebuild_failure_mid_transaction_restores_old_contents_and_metadata
    model = TestModel.new
    initial_spec = AssemblySpec.preset('simple_railing')
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]]
    initial_result = AssemblyBuilder.build_from_edges(
      model, edges_for(points, closed: false), initial_spec
    )
    root = initial_result[:group]
    transform = Geom::Transformation.axes(
      Geom::Point3d.new(50.0.mm.to_f, 25.0.mm.to_f, 0.0), X_AXIS, Y_AXIS, Z_AXIS
    )
    root.transformation = transform
    old_groups = root.entities.groups.dup
    old_face_count = total_faces(root.entities)
    old_metadata = AttributeStore.load_assembly(root)
    old_name = root.name
    model.reset_operations!
    model.failure_plan.reset!
    model.failure_plan.fail_face_on_call = 2

    new_spec = AssemblySpec.preset('fence_panel')
    assert_raises(GeometryError) { AssemblyBuilder.rebuild_group(model, root, new_spec) }

    assert_equal 1, model.operation_calls[:start]
    assert_equal 0, model.operation_calls[:commit]
    assert_equal 1, model.operation_calls[:abort]
    assert_equal 0, model.definitions.purge_calls
    assert_same root, model.active_entities.groups.first
    assert_same transform, root.transformation
    assert_equal old_groups, root.entities.groups
    assert_equal old_face_count, total_faces(root.entities)
    assert_equal old_name, root.name
    assert_equal old_metadata[:assembly_spec].to_h, AttributeStore.load_assembly(root)[:assembly_spec].to_h
    assert_path_points_close(points, AttributeStore.load_assembly(root)[:path_points_mm])

    model.failure_plan.reset!
    model.reset_operations!
    result = AssemblyBuilder.rebuild_group(model, root, new_spec)
    assert_same root, result[:group]
    assert_same transform, root.transformation
    assert_single_transaction(model, REBUILD_OPERATION)
    assert_equal new_spec.to_h, AttributeStore.load_assembly(root)[:assembly_spec].to_h
  end

  def test_m1_builder_and_attribute_store_load_compatibility
    model = TestModel.new
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0], [2000.0, 1500.0, 0.0]]
    edges = edges_for(points, closed: false)
    profile = ProfileSpec.new(profile_name: 'M1 Rail', preset: 'rect', width_mm: 100.0, height_mm: 200.0)

    result = M1Builder.build_from_edges(model, edges, profile)

    group = result[:group]
    assert_instance_of TestGroup, group
    assert_single_transaction(model, 'Profile Assembly: Build')
    assert_operator result[:face_count], :>, 0
    assert_equal result[:face_count], total_faces(group.entities)

    loaded = AttributeStore.load(group)
    refute_nil loaded
    assert_equal '1.0', loaded[:schema_version]
    assert_equal profile.to_h, loaded[:profile_spec].to_h
    refute loaded[:closed]
    assert_path_points_close(points, loaded[:path_points_mm])
    assert AttributeStore.profile_assembly?(group)
    refute AttributeStore.assembly_group?(group)
    assert_nil AttributeStore.load_assembly(group)
    assert_equal '1.0', AttributeStore.load_any(group)[:schema_version]

    model.reset_operations!
    assembly_spec = AssemblySpec.preset('simple_railing')
    assembly_result = AssemblyBuilder.build_from_edges(model, edges, assembly_spec)
    assert_single_transaction(model, BUILD_OPERATION)
    assert_equal '2.0', AttributeStore.load_assembly(assembly_result[:group])[:schema_version]
    assert_equal '1.0', AttributeStore.load(group)[:schema_version]
    assert_equal profile.to_h, AttributeStore.load(group)[:profile_spec].to_h
  end

  # --- M2-T4 audit revisions (B1 / M1 / M2 / M3 / N1) ---------------------

  def test_rebuild_group_rejects_group_owned_by_another_model_before_transaction
    model_a = TestModel.new
    model_b = TestModel.new
    model_a.materials.add('Oak')
    spec = AssemblySpec.from_hash(
      AssemblySpec.preset('simple_railing').to_h.merge('material_name' => 'Oak', 'tag_name' => 'OwnedTag')
    )
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]]
    root = AssemblyBuilder.build_from_edges(
      model_a, edges_for(points, closed: false), spec
    )[:group]
    custom_transform = Geom::Transformation.axes(
      Geom::Point3d.new(1234.0.mm.to_f, 567.0.mm.to_f, 89.0.mm.to_f), X_AXIS, Y_AXIS, Z_AXIS
    )
    root.transformation = custom_transform
    groups_before = root.entities.groups.dup
    metadata_before = AttributeStore.load_assembly(root)
    refute_empty groups_before
    refute_nil metadata_before
    model_a.reset_operations!
    model_b.reset_operations!

    error = assert_raises(GeometryError) do
      AssemblyBuilder.rebuild_group(model_b, root, spec)
    end
    assert_match(/model/i, error.message)
    assert_no_transaction(model_a)
    assert_no_transaction(model_b)
    assert_same custom_transform, root.transformation
    assert_equal groups_before, root.entities.groups
    assert_equal 'Assembly: Simple Railing', root.name
    assert_equal 'Oak', root.material.name
    assert_equal 'OwnedTag', root.layer.name
    assert_equal metadata_before[:assembly_spec].to_h, AttributeStore.load_assembly(root)[:assembly_spec].to_h
    assert_path_points_close(points, AttributeStore.load_assembly(root)[:path_points_mm])
  end

  def test_rebuild_group_clear_failure_and_residual_entities_abort_and_preserve_state
    [:fail, :residual].each do |clear_behavior|
      model = TestModel.new
      model.materials.add('Oak')
      initial_spec = AssemblySpec.from_hash(
        AssemblySpec.preset('simple_railing').to_h.merge('material_name' => 'Oak', 'tag_name' => 'OldTag')
      )
      points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]]
      root = AssemblyBuilder.build_from_edges(
        model, edges_for(points, closed: false), initial_spec
      )[:group]
      transform = Geom::Transformation.axes(
        Geom::Point3d.new(10.0.mm.to_f, 20.0.mm.to_f, 0.0), X_AXIS, Y_AXIS, Z_AXIS
      )
      root.transformation = transform
      old_groups = root.entities.groups.dup
      old_faces = total_faces(root.entities)
      old_name = root.name
      old_metadata = AttributeStore.load_assembly(root)
      refute_empty old_groups
      model.reset_operations!
      root.entities.clear_behavior = clear_behavior

      new_spec = AssemblySpec.preset('fence_panel')
      error = assert_raises(GeometryError) do
        AssemblyBuilder.rebuild_group(model, root, new_spec)
      end
      assert_match(/clear/i, error.message, "clear_behavior=#{clear_behavior}")
      assert_equal 1, model.operation_calls[:start], "clear_behavior=#{clear_behavior}"
      assert_equal 0, model.operation_calls[:commit], "clear_behavior=#{clear_behavior}"
      assert_equal 1, model.operation_calls[:abort], "clear_behavior=#{clear_behavior}"
      assert_equal 0, model.definitions.purge_calls
      assert_same transform, root.transformation
      assert_equal old_groups, root.entities.groups
      assert_equal old_faces, total_faces(root.entities)
      assert_equal old_name, root.name
      assert_equal 'Oak', root.material.name
      assert_equal 'OldTag', root.layer.name
      assert_equal old_metadata[:assembly_spec].to_h, AttributeStore.load_assembly(root)[:assembly_spec].to_h
      assert_path_points_close(points, AttributeStore.load_assembly(root)[:path_points_mm])
      root.entities.clear_behavior = :clear
    end
  end

  def test_preflight_rejects_path_vertices_too_close_for_v2_storage_before_transaction
    model = TestModel.new
    spec = AssemblySpec.new(
      assembly_name: 'Component Only',
      component_members: [
        ComponentMemberSpec.new(
          member_name: 'Post',
          source_type: 'parametric_box',
          width_mm: 60.0,
          depth_mm: 60.0,
          height_mm: 1000.0,
          spacing_mode: 'max_spacing',
          spacing_mm: 1500.0
        )
      ]
    )

    closed_path = path_data_for(
      [[0.0, 0.0, 0.0], [1000.0, 0.0, 0.0], [1000.0, 1000.0, 0.0], [0.0, 0.028, 0.0]],
      closed: true
    )
    error = assert_raises(GeometryError) do
      AssemblyBuilder.build_from_path(model, closed_path, spec)
    end
    assert_match(/too close/i, error.message)
    assert_no_transaction(model)
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size

    open_path = path_data_for([[0.0, 0.0, 0.0], [0.028, 0.0, 0.0]], closed: false)
    error = assert_raises(GeometryError) do
      AssemblyBuilder.build_from_path(model, open_path, spec)
    end
    assert_match(/too close/i, error.message)
    assert_no_transaction(model)
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size
  end

  def test_preflight_validates_zero_station_enabled_components_before_transaction
    model = TestModel.new
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]]
    edges = edges_for(points, closed: false)

    missing_definition_spec = AssemblySpec.new(
      assembly_name: 'Zero Station Missing Definition',
      profile_members: [ProfileMemberSpec.new(member_name: 'Rail')],
      component_members: [
        ComponentMemberSpec.new(
          member_name: 'Ghost Post',
          source_type: 'definition',
          definition_name: 'Missing',
          spacing_mode: 'corners_only',
          place_at_start: false,
          place_at_end: false,
          place_at_corners: false
        )
      ]
    )
    error = assert_raises(GeometryError) do
      AssemblyBuilder.build_from_edges(model, edges, missing_definition_spec)
    end
    assert_match(/Missing/, error.message)
    assert_no_transaction(model)
    assert_empty model.active_entities.groups

    tiny_box_spec = AssemblySpec.new(
      assembly_name: 'Zero Station Tiny Box',
      profile_members: [ProfileMemberSpec.new(member_name: 'Rail')],
      component_members: [
        ComponentMemberSpec.new(
          member_name: 'Ghost Box',
          source_type: 'parametric_box',
          width_mm: 0.01,
          spacing_mode: 'corners_only',
          place_at_start: false,
          place_at_end: false,
          place_at_corners: false
        )
      ]
    )
    error = assert_raises(GeometryError) do
      AssemblyBuilder.build_from_edges(model, edges, tiny_box_spec)
    end
    assert_match(/tolerance/i, error.message)
    assert_no_transaction(model)
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size
  end

  def test_start_operation_failure_raises_without_abort_or_mutation
    model = TestModel.new
    model.fail_start_operation = true
    spec = AssemblySpec.preset('simple_railing')
    edges = edges_for([[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]], closed: false)

    error = assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, edges, spec) }
    assert_match(/start operation/i, error.message)
    assert_equal 1, model.operation_calls[:start]
    assert_equal 0, model.operation_calls[:commit]
    assert_equal 0, model.operation_calls[:abort]
    assert_equal 0, model.definitions.purge_calls
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size
  end

  def test_commit_operation_failure_on_build_aborts_and_restores_model
    model = TestModel.new
    model.fail_commit_operation = true
    spec = AssemblySpec.new(
      assembly_name: 'Commit Fail Build',
      material_name: 'Steel',
      tag_name: 'BuildTag',
      component_members: [
        ComponentMemberSpec.new(
          member_name: 'Post',
          source_type: 'parametric_box',
          width_mm: 60.0,
          depth_mm: 60.0,
          height_mm: 1000.0
        )
      ]
    )
    edges = edges_for([[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]], closed: false)

    error = assert_raises(GeometryError) { AssemblyBuilder.build_from_edges(model, edges, spec) }
    assert_match(/commit operation/i, error.message)
    assert_equal 1, model.operation_calls[:start]
    assert_equal 1, model.operation_calls[:commit]
    assert_equal 1, model.operation_calls[:abort]
    assert_equal 0, model.definitions.purge_calls
    assert_empty model.active_entities.groups
    assert_equal 0, model.definitions.size
    assert_empty model.layers.add_calls
    assert_equal 0, model.layers.size
  end

  def test_commit_operation_failure_on_rebuild_restores_root_and_children
    model = TestModel.new
    model.materials.add('Oak')
    initial_spec = AssemblySpec.from_hash(
      AssemblySpec.preset('simple_railing').to_h.merge('material_name' => 'Oak', 'tag_name' => 'OldTag')
    )
    points = [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]]
    root = AssemblyBuilder.build_from_edges(
      model, edges_for(points, closed: false), initial_spec
    )[:group]
    transform = Geom::Transformation.axes(
      Geom::Point3d.new(50.0.mm.to_f, 25.0.mm.to_f, 0.0), X_AXIS, Y_AXIS, Z_AXIS
    )
    root.transformation = transform
    old_groups = root.entities.groups.dup
    old_faces = total_faces(root.entities)
    old_name = root.name
    old_metadata = AttributeStore.load_assembly(root)
    model.reset_operations!
    model.fail_commit_operation = true

    new_spec = AssemblySpec.from_hash(
      AssemblySpec.preset('fence_panel').to_h.merge('assembly_name' => 'Fence Rebuilt', 'material_name' => 'Oak')
    )
    error = assert_raises(GeometryError) do
      AssemblyBuilder.rebuild_group(model, root, new_spec)
    end
    assert_match(/commit operation/i, error.message)
    assert_equal 1, model.operation_calls[:start]
    assert_equal 1, model.operation_calls[:commit]
    assert_equal 1, model.operation_calls[:abort]
    assert_equal 0, model.definitions.purge_calls
    assert_same root, model.active_entities.groups.first
    assert_same transform, root.transformation
    assert_equal old_groups, root.entities.groups
    assert_equal old_faces, total_faces(root.entities)
    assert_equal old_name, root.name
    assert_equal 'Oak', root.material.name
    assert_equal 'OldTag', root.layer.name
    assert_equal old_metadata[:assembly_spec].to_h, AttributeStore.load_assembly(root)[:assembly_spec].to_h
    assert_path_points_close(points, AttributeStore.load_assembly(root)[:path_points_mm])
  end

  private

  def path_cases
    {
      straight: {
        points: [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0]],
        closed: false
      },
      l90: {
        points: [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0], [2000.0, 1500.0, 0.0]],
        closed: false
      },
      ramp_3d: {
        points: [[0.0, 0.0, 0.0], [2000.0, 0.0, 0.0], [2000.0, 1500.0, 800.0]],
        closed: false
      },
      closed_loop: {
        points: [[0.0, 0.0, 0.0], [4000.0, 0.0, 0.0], [4000.0, 3000.0, 0.0], [0.0, 3000.0, 0.0]],
        closed: true
      }
    }
  end

  def point_mm(x_mm, y_mm, z_mm)
    Geom::Point3d.new(x_mm.mm.to_f, y_mm.mm.to_f, z_mm.mm.to_f)
  end

  def path_data_for(points_mm, closed:)
    points = points_mm.map { |x, y, z| point_mm(x, y, z) }
    PathData.new(
      points: points,
      closed: closed,
      segment_count: closed ? points.size : points.size - 1
    )
  end

  def edges_for(points_mm, closed:)
    vertices = points_mm.map { |x, y, z| TestVertex.new(point_mm(x, y, z)) }
    edges = []
    (0...(vertices.size - 1)).each do |index|
      edges << TestEdge.new(vertices[index], vertices[index + 1])
    end
    edges << TestEdge.new(vertices.last, vertices.first) if closed
    edges
  end

  def expected_counts(spec, path)
    profile_count = spec.profile_members.count(&:enabled)
    stations_by_name = {}
    component_count = 0
    spec.component_members.each do |member|
      next unless member.enabled

      stations = PathSampler.sample_stations(path, member)
      stations_by_name[member.member_name] = stations
      component_count += stations.size
    end
    span_count = 0
    spec.span_members.each do |member|
      next unless member.enabled

      source_name = member.source_component_member
      stations = source_name.empty? ? nil : stations_by_name[source_name]
      intervals = PathSampler.sample_span_intervals(
        path, stations: stations, clear_gap_mm: member.clear_gap_mm
      )
      span_count += intervals.size
    end
    { profile_count: profile_count, component_count: component_count, span_count: span_count }
  end

  def total_faces(entities)
    entities.faces.size + entities.groups.sum { |group| total_faces(group.entities) }
  end

  def total_instances(entities)
    entities.instances.size + entities.groups.sum { |group| total_instances(group.entities) }
  end

  def assert_path_points_close(expected_points, actual_points)
    assert_equal expected_points.size, actual_points.size
    expected_points.zip(actual_points).each do |expected, actual|
      expected.zip(actual).each do |expected_coord, actual_coord|
        assert_in_delta expected_coord, actual_coord, 1.0e-4
      end
    end
  end

  def assert_single_transaction(model, expected_operation_name)
    assert_equal 1, model.operation_calls[:start]
    assert_equal 1, model.operation_calls[:commit]
    assert_equal 0, model.operation_calls[:abort]
    assert_equal 0, model.definitions.purge_calls
    starts = model.operations.select { |operation| operation[:type] == :start }
    assert_equal 1, starts.size
    assert_equal expected_operation_name, starts.first[:name]
    assert_equal true, starts.first[:disable_ui]
  end

  def assert_no_transaction(model)
    assert_equal({ start: 0, commit: 0, abort: 0 }, model.operation_calls)
    assert_empty model.operations
    assert_equal 0, model.definitions.purge_calls
  end

  def assert_build_result(model, result, spec, points_mm, closed:, label:)
    expected_path = path_data_for(points_mm, closed: closed)
    expected = expected_counts(spec, expected_path)

    assert_equal '2.0', result[:schema_version], "#{label}: schema version"
    assert_equal closed, result[:closed], "#{label}: closed flag"
    assert_single_transaction(model, BUILD_OPERATION)

    root = result[:group]
    assert_instance_of TestGroup, root, "#{label}: root group type"
    assert root.valid?, "#{label}: root group valid"
    assert_same root, model.active_entities.groups.last, "#{label}: root group parent"
    assert_equal "Assembly: #{spec.assembly_name}", root.name, "#{label}: root group name"

    assert_equal expected[:profile_count], result[:profile_count], "#{label}: profile_count"
    assert_equal expected[:component_count], result[:component_count], "#{label}: component_count"
    assert_equal expected[:span_count], result[:span_count], "#{label}: span_count"
    assert_equal result[:face_count], total_faces(root.entities), "#{label}: face_count"
    assert_operator result[:face_count], :>, 0, "#{label}: expected positive face_count"
    assert_equal expected[:component_count], total_instances(root.entities), "#{label}: instances"

    metadata = AttributeStore.load_assembly(root)
    refute_nil metadata, "#{label}: metadata must load as v2 assembly"
    assert_equal '2.0', metadata[:schema_version]
    assert_equal 'assembly', metadata[:kind]
    assert_equal spec.to_h, metadata[:assembly_spec].to_h
    assert_equal closed, metadata[:closed]
    assert_path_points_close(points_mm, metadata[:path_points_mm])
    assert AttributeStore.assembly_group?(root)
    refute AttributeStore.profile_assembly?(root)
    assert_nil AttributeStore.load(root)
    assert_equal '2.0', AttributeStore.load_any(root)[:schema_version]
  end

  def capture_miter_sweeps
    singleton = MiterSweep.singleton_class
    original = singleton.instance_method(:build_into)
    calls = []
    singleton.remove_method(:build_into)
    singleton.define_method(:build_into) do |*args, **kwargs|
      calls << [args, kwargs]
      original.bind_call(self, *args, **kwargs)
    end
    yield calls
  ensure
    singleton.remove_method(:build_into)
    singleton.define_method(:build_into, original)
  end
end
