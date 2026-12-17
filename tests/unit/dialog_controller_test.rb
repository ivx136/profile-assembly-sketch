# frozen_string_literal: true

require 'minitest/autorun'
require 'json'

src_root = File.expand_path('../../src', __dir__)
$LOAD_PATH.unshift(src_root) unless $LOAD_PATH.include?(src_root)

# ---------------------------------------------------------------------------
# Guarded compatibility shims for the one-process Ruby-only CI environment.
# Avoids defining Sketchup::Model#definitions or Sketchup::Group#entities so
# other unit test files can still install their own full SketchUp mocks
# regardless of ASC/DESC load order.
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

  X_AXIS = Geom::Vector3d.new(1, 0, 0) unless defined?(X_AXIS)
  Y_AXIS = Geom::Vector3d.new(0, 1, 0) unless defined?(Y_AXIS)
  Z_AXIS = Geom::Vector3d.new(0, 0, 1) unless defined?(Z_AXIS)
end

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

unless Sketchup.respond_to?(:active_model)
  module Sketchup
    def self.active_model
      nil
    end
  end
end

module Sketchup
  Model = Class.new unless const_defined?(:Model, false)
  Edge = Class.new unless const_defined?(:Edge, false)
  Entities = Class.new unless const_defined?(:Entities, false)
  ComponentDefinition = Class.new unless const_defined?(:ComponentDefinition, false)
end

unless Sketchup.const_defined?(:Group, false)
  module Sketchup
    class Group
      attr_reader :dictionaries

      def initialize(valid: true)
        @valid = valid
        @dictionaries = {}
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
  end
end

module UI
  unless const_defined?(:HtmlDialog, false)
    class HtmlDialog
      STYLE_DIALOG = 0 unless const_defined?(:STYLE_DIALOG, false)
    end
  end
end

require 'dev_profile_assembly/ui/dialog_controller'

class DialogControllerTest < Minitest::Test
  DialogController = DevName::ProfileAssembly::UI::DialogController
  ProfileSpec = DevName::ProfileAssembly::Core::Schema::ProfileSpec
  AssemblySpec = DevName::ProfileAssembly::Core::Schema::AssemblySpec
  AttributeStore = DevName::ProfileAssembly::Core::Schema::AttributeStore
  Builder = DevName::ProfileAssembly::Core::Builder
  AssemblyBuilder = DevName::ProfileAssembly::Core::AssemblyBuilder
  PathError = DevName::ProfileAssembly::Core::Geometry::PathError
  GeometryError = DevName::ProfileAssembly::Core::Geometry::GeometryError

  FakeVertex = Struct.new(:position)

  class FakeEdge < Sketchup::Edge
    attr_reader :start, :end

    def initialize(p0, p1, valid: true)
      @start = FakeVertex.new(p0)
      @end = FakeVertex.new(p1)
      @valid = valid
    end

    def valid?
      @valid
    end
  end

  class FakeGroup < Sketchup::Group
    attr_accessor :name, :entityID

    def initialize(name: 'Group', entity_id: 101, valid: true)
      super(valid: valid)
      @name = name
      @entityID = entity_id
    end
  end

  class FakeDefinition < Sketchup::ComponentDefinition
    attr_reader :name

    def initialize(name, valid: true, group: false, image: false)
      @name = name
      @valid = valid
      @group = group
      @image = image
    end

    def valid?
      @valid
    end

    def group?
      @group
    end

    def image?
      @image
    end
  end

  class FakeModel < Sketchup::Model
    attr_accessor :selection
    attr_reader :definitions

    def initialize(selection: [], definitions: [])
      @selection = selection
      @definitions = definitions
    end
  end

  class FakeHtmlDialog
    attr_reader :options, :file_path, :scripts, :callbacks,
                :bring_to_front_count, :show_count, :close_count

    def initialize(options)
      @options = options
      @file_path = nil
      @scripts = []
      @callbacks = {}
      @on_closed = nil
      @visible = false
      @bring_to_front_count = 0
      @show_count = 0
      @close_count = 0
    end

    def add_action_callback(name, &block)
      @callbacks[name] = block
    end

    def set_on_closed(&block)
      @on_closed = block
    end

    def set_file(path)
      @file_path = path
    end

    def show
      @visible = true
      @show_count += 1
    end

    def bring_to_front
      @bring_to_front_count += 1
    end

    def close
      @visible = false
      @close_count += 1
      @on_closed&.call
    end

    def simulate_window_x_close
      @visible = false
      @on_closed&.call
    end

    def visible?
      @visible
    end

    def execute_script(script)
      @scripts << script
    end

    def trigger(name, *args)
      block = @callbacks.fetch(name)
      block.call(nil, *args)
    end

    def dispatches
      @scripts.map do |script|
        match = /\Awindow\.ProfileAssemblyUI\.([A-Za-z0-9_]+)\((.*)\)\z/m.match(script)
        raise "Unexpected execute_script call: #{script}" unless match

        { handler: match[1], payload: JSON.parse(match[2]) }
      end
    end

    def last_dispatch
      dispatches.last
    end
  end

  def setup
    @restorers = []
    @dialogs = []
    @model = FakeModel.new
    DialogController.close

    test_case = self
    stub_singleton(::UI::HtmlDialog, :new) do |**opts|
      dialog = FakeHtmlDialog.new(opts)
      test_case.instance_variable_get(:@dialogs) << dialog
      dialog
    end
    stub_singleton(Sketchup, :active_model) { test_case.instance_variable_get(:@model) }
  end

  def teardown
    DialogController.close
  ensure
    @restorers.reverse_each(&:call)
  end

  def stub_singleton(target, method_name, &replacement)
    sym = method_name.to_sym
    eigenclass = target.singleton_class
    defined_locally = eigenclass.method_defined?(sym, false) || eigenclass.private_method_defined?(sym, false)
    was_private = eigenclass.private_method_defined?(sym, false)
    original_method = eigenclass.instance_method(sym) if defined_locally
    eigenclass.define_method(sym, &replacement)

    @restorers << lambda do
      if defined_locally
        eigenclass.define_method(sym, original_method)
        eigenclass.send(:private, sym) if was_private
      elsif eigenclass.method_defined?(sym, false) || eigenclass.private_method_defined?(sym, false)
        eigenclass.remove_method(sym)
      end
    end
  end

  def pt(x_mm, y_mm = 0.0, z_mm = 0.0)
    Geom::Point3d.new(x_mm.mm, y_mm.mm, z_mm.mm)
  end

  def make_open_edges
    [
      FakeEdge.new(pt(0, 0, 0), pt(1000, 0, 0)),
      FakeEdge.new(pt(1000, 0, 0), pt(1000, 800, 0))
    ]
  end

  def make_closed_edges
    [
      FakeEdge.new(pt(0, 0, 0), pt(1000, 0, 0)),
      FakeEdge.new(pt(1000, 0, 0), pt(1000, 1000, 0)),
      FakeEdge.new(pt(1000, 1000, 0), pt(0, 1000, 0)),
      FakeEdge.new(pt(0, 1000, 0), pt(0, 0, 0))
    ]
  end

  def make_assembly_group(name: 'Assembly: Simple Railing', entity_id: 42, preset: 'simple_railing')
    group = FakeGroup.new(name: name, entity_id: entity_id)
    spec = AssemblySpec.preset(preset)
    AttributeStore.save_assembly(group, spec, [pt(0), pt(2000)], closed: false)
    group
  end

  def make_v1_profile_group(name: 'Profile Assembly: Rect', entity_id: 77)
    group = FakeGroup.new(name: name, entity_id: entity_id)
    AttributeStore.save(group, ProfileSpec.new, [pt(0), pt(1500)], closed: false)
    group
  end

  def open_ready_dialog
    dialog = DialogController.show
    dialog.trigger('ready')
    dialog
  end

  def test_singleton_show_bring_to_front_close_and_reopen_lifecycle
    refute DialogController.visible?

    d1 = DialogController.show
    assert DialogController.visible?
    assert_equal 1, d1.show_count
    assert_equal 0, d1.bring_to_front_count
    assert File.exist?(d1.file_path)

    d2 = DialogController.show
    assert_same d1, d2
    assert_equal 1, d1.bring_to_front_count
    assert_equal 1, @dialogs.size

    d1.simulate_window_x_close
    refute DialogController.visible?

    d3 = DialogController.show
    refute_same d1, d3
    assert DialogController.visible?
    assert_equal 2, @dialogs.size

    # Closing the stale dialog instance must not tear down the active dialog.
    d1.simulate_window_x_close
    assert DialogController.visible?

    # Callbacks from stale dialog instance must be ignored across M1 & M2 actions.
    d3.trigger('ready')
    before = d3.scripts.size
    stale_builder_calls = 0
    stub_singleton(Builder, :build_from_selection) { |_m, _s| stale_builder_calls += 1; {} }
    stub_singleton(AssemblyBuilder, :build_from_selection) { |_m, _s| stale_builder_calls += 1; {} }
    stub_singleton(AssemblyBuilder, :rebuild_group) { |_m, _g, _s| stale_builder_calls += 1; {} }

    d1.trigger('get_selection_info')
    d1.trigger('load_assembly_preset', 'simple_railing')
    d1.trigger('load_selected_assembly', JSON.generate({ request_id: 1 }))
    d1.trigger('build_profile', JSON.generate({ preset: 'rect' }))
    d1.trigger('build_assembly', JSON.generate(AssemblySpec.preset('simple_railing').to_h))
    d1.trigger(
      'update_assembly',
      JSON.generate({
        target_entity_id: 1,
        target_model_id: @model.object_id,
        assembly: AssemblySpec.preset('simple_railing').to_h
      })
    )
    assert_equal before, d3.scripts.size
    assert_empty d1.scripts
    assert_equal 0, stale_builder_calls
    refute DialogController.instance_variable_get(:@building)
  end

  def test_with_build_lock_blocks_all_build_callbacks_before_ready
    dialog = DialogController.show
    builder_calls = 0
    stub_singleton(Builder, :build_from_selection) { |_m, _s| builder_calls += 1; {} }
    stub_singleton(AssemblyBuilder, :build_from_selection) { |_m, _s| builder_calls += 1; {} }
    stub_singleton(AssemblyBuilder, :rebuild_group) { |_m, _g, _s| builder_calls += 1; {} }

    dialog.trigger('build_profile', JSON.generate({ preset: 'rect' }))
    dialog.trigger('build_assembly', JSON.generate(AssemblySpec.preset('simple_railing').to_h))
    dialog.trigger(
      'update_assembly',
      JSON.generate({
        target_entity_id: 42,
        target_model_id: @model.object_id,
        assembly: AssemblySpec.preset('simple_railing').to_h
      })
    )

    assert_equal 0, builder_calls
    assert_empty dialog.scripts
    refute DialogController.instance_variable_get(:@building)
  end

  def test_stub_singleton_restores_inherited_method_owner_to_class
    klass = Class.new
    assert_equal Class, klass.method(:new).owner

    stub_singleton(klass, :new) { :stubbed }
    assert_equal :stubbed, klass.new
    assert_equal klass.singleton_class, klass.method(:new).owner

    @restorers.pop.call
    assert_equal Class, klass.method(:new).owner
  end

  def test_dispatch_requires_allowed_handler_visible_and_ready
    d = DialogController.show
    assert_raises(ArgumentError) { DialogController.dispatch('evilHandler', {}) }
    refute DialogController.dispatch('onSelectionInfo', { ok: true })

    d.trigger('ready')
    DialogController::ALLOWED_HANDLERS.each do |handler|
      assert DialogController.dispatch(handler, { handler: handler })
    end
    assert_equal DialogController::ALLOWED_HANDLERS,
                 d.dispatches.last(DialogController::ALLOWED_HANDLERS.size).map { |entry| entry[:handler] }

    DialogController.close
    refute DialogController.dispatch('onInit', {})
  end

  def test_ready_sends_m1_and_m2_initial_payload_with_filtered_sorted_definitions
    @model = FakeModel.new(
      selection: make_open_edges,
      definitions: [
        FakeDefinition.new('Z_Baluster'),
        FakeDefinition.new('A_Post'),
        FakeDefinition.new('A_Post'),
        FakeDefinition.new('GroupDef', group: true),
        FakeDefinition.new('ImageDef', image: true),
        FakeDefinition.new('InvalidDef', valid: false),
        FakeDefinition.new('')
      ]
    )

    dialog = open_ready_dialog
    msg = dialog.last_dispatch
    assert_equal 'onInit', msg[:handler]
    payload = msg[:payload]

    # M1 fields
    assert_equal ProfileSpec.new.to_h, payload['defaults']
    assert_equal ProfileSpec::VALID_PRESETS, payload['presets']
    assert_equal ProfileSpec::VALID_ANCHORS, payload['anchors']
    assert payload.dig('selection', 'valid')

    # M2 fields
    assert_equal AssemblySpec::VALID_PRESETS, payload['assembly_preset_names']
    AssemblySpec::VALID_PRESETS.each do |preset_name|
      assert_equal AssemblySpec.preset(preset_name).to_h, payload.dig('assembly_presets', preset_name)
    end
    assert_equal AssemblySpec.preset('simple_railing').to_h, payload['assembly_defaults']
    assert_equal %w[A_Post Z_Baluster], payload['available_definitions']
    assert_equal %w[parametric_box parametric_cylinder definition], payload['component_source_types']
    assert_equal %w[max_spacing fixed_spacing corners_only], payload['spacing_modes']
    assert_equal %w[panel picket_rail custom_profile], payload['span_types']
    assert payload['member_defaults'].key?('profile')
    assert payload['member_defaults'].key?('component')
    assert payload['member_defaults'].key?('span')
  end

  def test_selection_summary_covers_no_model_edges_v1_and_v2_groups
    no_model = DialogController.selection_summary(nil)
    refute no_model[:valid]
    assert_nil no_model[:selected_assembly]
    assert_equal [], no_model[:available_definitions]

    open_sum = DialogController.selection_summary(FakeModel.new(selection: make_open_edges))
    assert open_sum[:valid]
    assert_equal 2, open_sum[:edge_count]
    assert_equal 2, open_sum[:segment_count]
    refute open_sum[:closed]
    assert_nil open_sum[:selected_assembly]

    closed_sum = DialogController.selection_summary(FakeModel.new(selection: make_closed_edges))
    assert closed_sum[:valid]
    assert closed_sum[:closed]
    assert_equal 4, closed_sum[:segment_count]

    bad_edge_sum = DialogController.selection_summary(FakeModel.new(selection: [FakeEdge.new(pt(0), pt(0))]))
    refute bad_edge_sum[:valid]
    assert_nil bad_edge_sum[:selected_assembly]

    asm_group = make_assembly_group(name: 'Assembly: Main Fence', entity_id: 555, preset: 'fence_panel')
    asm_model = FakeModel.new(selection: [asm_group])
    asm_sum = DialogController.selection_summary(asm_model)
    refute asm_sum[:valid] # Not an edge path
    assert asm_sum[:selected_assembly][:valid]
    assert_equal 'Assembly: Main Fence', asm_sum[:selected_assembly][:group_name]
    assert_equal 555, asm_sum[:selected_assembly][:entity_id]
    assert_equal asm_model.object_id, asm_sum[:selected_assembly][:model_id]
    assert_equal AssemblySpec.preset('fence_panel').to_h, asm_sum[:selected_assembly][:assembly]
    assert_equal 2, asm_sum[:selected_assembly][:path_point_count]
    refute asm_sum[:selected_assembly][:closed]

    # Corrupt v2 metadata
    corrupt_group = make_assembly_group(entity_id: 99)
    corrupt_group.attribute_dictionary(AttributeStore::DICTIONARY_NAME)['assembly_json'] = '{broken'
    corrupt_sum = DialogController.selection_summary(FakeModel.new(selection: [corrupt_group]))
    refute corrupt_sum[:selected_assembly][:valid]

    # Multiple assembly groups
    multi_sum = DialogController.selection_summary(
      FakeModel.new(selection: [make_assembly_group(entity_id: 1), make_assembly_group(entity_id: 2)])
    )
    refute multi_sum[:selected_assembly][:valid]
    assert_equal 2, multi_sum[:selected_assembly][:count]

    # Mixed selection (1 assembly group + 1 edge)
    mixed_sum = DialogController.selection_summary(FakeModel.new(selection: [asm_group, make_open_edges.first]))
    refute mixed_sum[:selected_assembly][:valid]

    # v1.0 profile group must NOT be treated as v2 assembly
    v1_sum = DialogController.selection_summary(FakeModel.new(selection: [make_v1_profile_group]))
    assert_nil v1_sum[:selected_assembly]
  end

  def test_get_selection_info_callback_dispatches_on_selection_info
    dialog = open_ready_dialog
    @model = FakeModel.new(selection: make_open_edges, definitions: [FakeDefinition.new('Post_A')])

    dialog.trigger('get_selection_info')
    msg = dialog.last_dispatch
    assert_equal 'onSelectionInfo', msg[:handler]
    assert msg[:payload]['valid']
    assert_equal ['Post_A'], msg[:payload]['available_definitions']
  end

  def test_load_assembly_preset_happy_and_error_paths
    dialog = open_ready_dialog

    AssemblySpec::VALID_PRESETS.each do |preset_name|
      dialog.trigger('load_assembly_preset', preset_name)
      msg = dialog.last_dispatch
      assert_equal 'onAssemblyPreset', msg[:handler]
      assert msg[:payload]['ok']
      assert_equal preset_name, msg[:payload]['preset_name']
      assert_nil msg[:payload]['request_id']
      assert_equal AssemblySpec.preset(preset_name).to_h, msg[:payload]['assembly']
    end

    # Envelope with request_id (M1 async sequence tracking)
    dialog.trigger('load_assembly_preset', JSON.generate({ preset_name: 'fence_panel', request_id: 17 }))
    env_ok = dialog.last_dispatch
    assert_equal 'onAssemblyPreset', env_ok[:handler]
    assert env_ok[:payload]['ok']
    assert_equal 17, env_ok[:payload]['request_id']
    assert_equal 'fence_panel', env_ok[:payload]['preset_name']

    dialog.trigger('load_assembly_preset', JSON.generate({ preset_name: 'unknown_preset', request_id: 18 }))
    env_err = dialog.last_dispatch
    assert_equal 'onAssemblyPreset', env_err[:handler]
    refute env_err[:payload]['ok']
    assert_equal 18, env_err[:payload]['request_id']
    assert_nil env_err[:payload]['assembly']

    ['unknown_preset', nil, 123, JSON.generate({ preset_name: 'simple_railing', request_id: 'bad' })].each do |bad_preset|
      dialog.trigger('load_assembly_preset', bad_preset)
      msg = dialog.last_dispatch
      assert_equal 'onAssemblyPreset', msg[:handler]
      refute msg[:payload]['ok']
      assert_nil msg[:payload]['assembly']
    end
  end

  def test_load_selected_assembly_happy_and_fail_fast_errors
    dialog = open_ready_dialog
    asm_group = make_assembly_group(name: 'Assembly: Curb', entity_id: 303, preset: 'curb_guardrail')
    @model = FakeModel.new(selection: [asm_group])

    dialog.trigger('load_selected_assembly')
    msg = dialog.last_dispatch
    assert_equal 'onAssemblyLoaded', msg[:handler]
    assert msg[:payload]['ok']
    assert_equal 'Assembly: Curb', msg[:payload]['group_name']
    assert_equal 303, msg[:payload]['entity_id']
    assert_equal @model.object_id, msg[:payload]['model_id']
    assert_nil msg[:payload]['request_id']
    assert_equal AssemblySpec.preset('curb_guardrail').to_h, msg[:payload]['assembly']

    # Envelope with request_id (M1 async sequence tracking)
    dialog.trigger('load_selected_assembly', JSON.generate({ request_id: 23 }))
    req_msg = dialog.last_dispatch
    assert_equal 'onAssemblyLoaded', req_msg[:handler]
    assert req_msg[:payload]['ok']
    assert_equal 23, req_msg[:payload]['request_id']

    # Error response still echoes valid request_id so UI clears pending lock
    @model = FakeModel.new(selection: [])
    dialog.trigger('load_selected_assembly', JSON.generate({ request_id: 24 }))
    req_err = dialog.last_dispatch
    assert_equal 'onAssemblyLoaded', req_err[:handler]
    refute req_err[:payload]['ok']
    assert_equal 24, req_err[:payload]['request_id']

    # Fail-fast cases
    corrupt_group = make_assembly_group(entity_id: 404)
    corrupt_group.attribute_dictionary(AttributeStore::DICTIONARY_NAME)['path_points_mm'] = '[]'
    [
      FakeModel.new(selection: []),
      FakeModel.new(selection: [asm_group, make_assembly_group(entity_id: 304)]),
      FakeModel.new(selection: [asm_group, make_open_edges.first]),
      FakeModel.new(selection: [corrupt_group]),
      nil
    ].each do |bad_model|
      @model = bad_model
      dialog.trigger('load_selected_assembly')
      err = dialog.last_dispatch
      assert_equal 'onAssemblyLoaded', err[:handler]
      refute err[:payload]['ok']
      assert_nil err[:payload]['assembly']
    end
  end

  def test_build_profile_m1_compatibility_and_error_handling
    dialog = open_ready_dialog
    captured = []
    stub_singleton(Builder, :build_from_selection) do |model, spec|
      captured << [model, spec]
      {
        group: FakeGroup.new(name: "Profile Assembly: #{spec.profile_name}"),
        face_count: 10,
        edge_count: 20,
        closed: false
      }
    end

    # JSON string with HTML characters in name
    dialog.trigger('build_profile', JSON.generate({ profile_name: '<b>Rail</b>', width_mm: 80, height_mm: 120 }))
    ok_msg = dialog.last_dispatch
    assert_equal 'onBuildResult', ok_msg[:handler]
    assert ok_msg[:payload]['ok']
    assert_equal 'profile', ok_msg[:payload]['mode']
    assert_equal 'Profile Assembly: <b>Rail</b>', ok_msg[:payload]['group_name']
    assert_equal 10, ok_msg[:payload]['face_count']
    assert_equal 1, captured.size

    # Direct Hash payload
    dialog.trigger('build_profile', { 'preset' => 'rect', 'width_mm' => 50, 'height_mm' => 100 })
    assert dialog.last_dispatch[:payload]['ok']
    assert_equal 2, captured.size

    # Validation / JSON errors must not reach Builder
    ['{bad', '[1,2]', nil, JSON.generate({ preset: 'custom', points_mm: nil }), '{"unknown":1}'].each do |bad|
      dialog.trigger('build_profile', bad)
      err = dialog.last_dispatch
      assert_equal 'onBuildResult', err[:handler]
      refute err[:payload]['ok']
    end
    assert_equal 2, captured.size

    # Domain errors raised by Builder
    [PathError.new('No edges'), GeometryError.new('Collapsed')].each do |error|
      stub_singleton(Builder, :build_from_selection) { |_m, _s| raise error }
      dialog.trigger('build_profile', JSON.generate({ preset: 'rect' }))
      err = dialog.last_dispatch
      refute err[:payload]['ok']
      assert_equal error.message, err[:payload]['message']
    end
  end

  def test_build_assembly_happy_path_and_fail_fast_errors
    dialog = open_ready_dialog
    captured = []
    stub_singleton(AssemblyBuilder, :build_from_selection) do |model, spec|
      captured << [model, spec]
      {
        group: FakeGroup.new(name: "Assembly: #{spec.assembly_name}", entity_id: 808),
        profile_count: spec.profile_members.count(&:enabled),
        component_count: 3,
        span_count: 2,
        face_count: 42,
        closed: false,
        schema_version: '2.0'
      }
    end

    spec_hash = AssemblySpec.preset('simple_railing').to_h
    dialog.trigger('build_assembly', JSON.generate(spec_hash))
    msg = dialog.last_dispatch
    assert_equal 'onBuildResult', msg[:handler]
    payload = msg[:payload]
    assert payload['ok']
    assert_equal 'assembly', payload['mode']
    assert_equal 'build', payload['action']
    assert_equal 'Assembly: Simple Railing', payload['group_name']
    assert_equal 808, payload['entity_id']
    assert_equal 1, payload['profile_count']
    assert_equal 3, payload['component_count']
    assert_equal 2, payload['span_count']
    assert_equal({ 'profiles' => 1, 'components' => 3, 'spans' => 2 }, payload['member_counts'])
    assert_equal 42, payload['face_count']
    assert_equal '2.0', payload['schema_version']
    assert_equal 1, captured.size

    # Direct Hash payload
    dialog.trigger('build_assembly', AssemblySpec.preset('fence_panel').to_h)
    assert dialog.last_dispatch[:payload]['ok']
    assert_equal 2, captured.size

    # Invalid payloads rejected before calling AssemblyBuilder
    bad_payloads = [
      '{bad_json',
      '[1, 2, 3]',
      nil,
      JSON.generate(spec_hash.merge('unknown_key' => 1)),
      JSON.generate(spec_hash.merge('profile_members' => [], 'component_members' => [], 'span_members' => []))
    ]
    bad_payloads.each do |bad|
      dialog.trigger('build_assembly', bad)
      err = dialog.last_dispatch
      assert_equal 'onBuildResult', err[:handler]
      refute err[:payload]['ok']
      assert_equal 'assembly', err[:payload]['mode']
      assert_equal 'build', err[:payload]['action']
    end
    assert_equal 2, captured.size

    # GeometryError / PathError forwarded cleanly
    [PathError.new('Select valid edges'), GeometryError.new('Missing definition')].each do |error|
      stub_singleton(AssemblyBuilder, :build_from_selection) { |_m, _s| raise error }
      dialog.trigger('build_assembly', JSON.generate(spec_hash))
      err = dialog.last_dispatch
      refute err[:payload]['ok']
      assert_equal 'assembly', err[:payload]['mode']
      assert_equal error.message, err[:payload]['message']
    end
  end

  def test_update_assembly_happy_path_and_selection_guards
    dialog = open_ready_dialog
    asm_group = make_assembly_group(name: 'Assembly: Editable', entity_id: 909, preset: 'simple_railing')
    other_group = make_assembly_group(name: 'Assembly: Other', entity_id: 999, preset: 'simple_railing')
    same_id_other_model_group = make_assembly_group(name: 'Assembly: Other Model', entity_id: 909, preset: 'simple_railing')
    rebuilt_calls = []
    stub_singleton(AssemblyBuilder, :rebuild_group) do |model, group, spec|
      rebuilt_calls << [model, group, spec]
      {
        group: group,
        profile_count: spec.profile_members.count(&:enabled),
        component_count: 2,
        span_count: 1,
        face_count: 30,
        closed: false,
        schema_version: '2.0'
      }
    end

    @model = FakeModel.new(selection: [asm_group])
    updated_hash = AssemblySpec.preset('fence_panel').to_h
    valid_envelope = {
      target_entity_id: 909,
      target_model_id: @model.object_id,
      assembly: updated_hash
    }
    dialog.trigger('update_assembly', JSON.generate(valid_envelope))
    msg = dialog.last_dispatch
    assert_equal 'onBuildResult', msg[:handler]
    assert msg[:payload]['ok']
    assert_equal 'assembly', msg[:payload]['mode']
    assert_equal 'update', msg[:payload]['action']
    assert_equal 'Assembly: Editable', msg[:payload]['group_name']
    assert_equal 909, msg[:payload]['entity_id']
    assert_equal @model.object_id, msg[:payload]['model_id']
    assert_equal 1, rebuilt_calls.size
    assert_same asm_group, rebuilt_calls.first[1]
    assert_equal 'Fence Panel', rebuilt_calls.first[2].assembly_name

    # 1. B1: Different group (different entityID) within the SAME model instance
    @model.selection = [other_group]
    dialog.trigger('update_assembly', JSON.generate(valid_envelope))
    same_model_err = dialog.last_dispatch
    assert_equal 'onBuildResult', same_model_err[:handler]
    refute same_model_err[:payload]['ok']
    assert_includes same_model_err[:payload]['message'], 'Selected assembly changed'

    # 2. B1: Different model with the SAME entityID and full target_model_id
    other_model = FakeModel.new(selection: [same_id_other_model_group])
    @model = other_model
    dialog.trigger('update_assembly', JSON.generate(valid_envelope))
    other_model_err = dialog.last_dispatch
    assert_equal 'onBuildResult', other_model_err[:handler]
    refute other_model_err[:payload]['ok']
    assert_includes other_model_err[:payload]['message'], 'Active SketchUp model changed'

    # 3. B1: Missing, nil, or non-Integer target_model_id / target_entity_id & selection guards
    corrupt_group = make_assembly_group(entity_id: 910)
    corrupt_group.attribute_dictionary(AttributeStore::DICTIONARY_NAME)['assembly_json'] = '{}'
    original_model = FakeModel.new(selection: [asm_group])
    original_envelope = valid_envelope.merge(target_model_id: original_model.object_id)

    bad_cases = [
      [original_model, JSON.generate({ target_entity_id: 909, assembly: updated_hash })],
      [original_model, JSON.generate({ target_entity_id: 909, target_model_id: nil, assembly: updated_hash })],
      [original_model, JSON.generate({ target_entity_id: 909, target_model_id: '123', assembly: updated_hash })],
      [original_model, JSON.generate(updated_hash)],
      [
        original_model,
        JSON.generate({ target_entity_id: nil, target_model_id: original_model.object_id, assembly: updated_hash })
      ],
      [
        original_model,
        JSON.generate({ target_entity_id: '909', target_model_id: original_model.object_id, assembly: updated_hash })
      ],
      [
        original_model,
        JSON.generate({ target_entity_id: 909, target_model_id: original_model.object_id, extra: 1, assembly: updated_hash })
      ],
      [FakeModel.new(selection: []), JSON.generate(original_envelope)],
      [FakeModel.new(selection: [asm_group, make_assembly_group(entity_id: 911)]), JSON.generate(original_envelope)],
      [FakeModel.new(selection: [asm_group, make_open_edges.first]), JSON.generate(original_envelope)],
      [FakeModel.new(selection: [corrupt_group]), JSON.generate(original_envelope)],
      [nil, JSON.generate(original_envelope)],
      [original_model, '{bad_json']
    ]
    bad_cases.each do |bad_model, payload|
      @model = bad_model
      dialog.trigger('update_assembly', payload)
      err = dialog.last_dispatch
      assert_equal 'onBuildResult', err[:handler]
      refute err[:payload]['ok']
      assert_equal 'assembly', err[:payload]['mode']
      assert_equal 'update', err[:payload]['action']
    end
    assert_equal 1, rebuilt_calls.size
  end

  def test_non_custom_span_preserves_optional_profile_spec_and_nil_across_load_update
    dialog = open_ready_dialog
    optional_profile = ProfileSpec.new(
      profile_name: 'Optional Span Profile',
      preset: 'l_angle',
      width_mm: 40.0,
      height_mm: 60.0,
      thickness_mm: 8.0
    )
    spec = AssemblySpec.new(
      assembly_name: 'Optional Profile Roundtrip',
      component_members: [DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec.new(member_name: 'Post')],
      span_members: [
        DevName::ProfileAssembly::Core::Schema::SpanMemberSpec.new(
          member_name: 'Panel With Profile',
          span_type: 'panel',
          source_component_member: 'Post',
          profile_spec: optional_profile
        ),
        DevName::ProfileAssembly::Core::Schema::SpanMemberSpec.new(
          member_name: 'Rail Without Profile',
          span_type: 'picket_rail',
          source_component_member: 'Post',
          profile_spec: nil
        )
      ]
    )
    asm_group = FakeGroup.new(name: 'Assembly: Optional Span', entity_id: 1201)
    AttributeStore.save_assembly(asm_group, spec, [pt(0), pt(2000)], closed: false)
    @model = FakeModel.new(selection: [asm_group])

    dialog.trigger('load_selected_assembly', JSON.generate({ request_id: 1 }))
    loaded = dialog.last_dispatch[:payload]
    assert loaded['ok']
    loaded_spans = loaded.dig('assembly', 'span_members')
    assert_equal optional_profile.to_h, loaded_spans[0]['profile_spec']
    assert_nil loaded_spans[1]['profile_spec']

    rebuilt_specs = []
    stub_singleton(AssemblyBuilder, :rebuild_group) do |_model, group, new_spec|
      rebuilt_specs << new_spec
      {
        group: group,
        profile_count: 0,
        component_count: 2,
        span_count: 2,
        face_count: 20,
        closed: false,
        schema_version: '2.0'
      }
    end

    dialog.trigger(
      'update_assembly',
      JSON.generate({
        target_entity_id: loaded['entity_id'],
        target_model_id: loaded['model_id'],
        assembly: loaded['assembly']
      })
    )
    assert dialog.last_dispatch[:payload]['ok']
    assert_equal 1, rebuilt_specs.size
    assert_equal optional_profile.to_h, rebuilt_specs.first.span_members[0].profile_spec.to_h
    assert_nil rebuilt_specs.first.span_members[1].profile_spec
  end

  def test_building_lock_prevents_reentrancy_and_resets_after_error
    dialog = open_ready_dialog
    nested_calls = 0

    stub_singleton(AssemblyBuilder, :build_from_selection) do |_model, _spec|
      nested_calls += 1
      # Attempt re-entrant calls while @building is active
      dialog.trigger('build_assembly', AssemblySpec.preset('simple_railing').to_h)
      dialog.trigger('build_profile', { 'preset' => 'rect' })
      dialog.trigger(
        'update_assembly',
        { target_entity_id: 42, target_model_id: @model.object_id, assembly: AssemblySpec.preset('simple_railing').to_h }
      )
      raise GeometryError, 'Simulated failure inside build'
    end

    dialog.trigger('build_assembly', AssemblySpec.preset('simple_railing').to_h)
    assert_equal 1, nested_calls
    refute DialogController.instance_variable_get(:@building)
    err = dialog.last_dispatch
    refute err[:payload]['ok']
    assert_equal 'Simulated failure inside build', err[:payload]['message']

    # Lock must be released so subsequent calls work
    stub_singleton(AssemblyBuilder, :build_from_selection) do |_model, spec|
      {
        group: FakeGroup.new(name: "Assembly: #{spec.assembly_name}"),
        profile_count: 1,
        component_count: 1,
        span_count: 1,
        face_count: 24,
        closed: false,
        schema_version: '2.0'
      }
    end
    dialog.trigger('build_assembly', AssemblySpec.preset('simple_railing').to_h)
    assert dialog.last_dispatch[:payload]['ok']
  end

  def test_dialog_html_is_offline_safe_and_exposes_all_m1_m2_hooks
    html_path = File.expand_path('../../src/dev_profile_assembly/ui/dialog.html', __dir__)
    html = File.read(html_path, encoding: 'UTF-8')
    assert html.valid_encoding?

    # Zero unsafe DOM injection sinks or external URLs (only SVG namespace allowed)
    %w[innerHTML outerHTML insertAdjacentHTML document.write].each do |sink|
      refute_includes html, sink, "dialog.html must not use #{sink}"
    end
    urls = html.scan(%r{https?://[^\s'"<>]+})
    assert_equal ['http://www.w3.org/2000/svg'], urls.uniq

    # All JS handlers called by DialogController must exist
    DialogController::ALLOWED_HANDLERS.each do |handler|
      assert_match(/\b#{Regexp.escape(handler)}\s*:/, html)
    end

    # All Ruby callbacks wired by DialogController must be invoked
    %w[
      ready
      get_selection_info
      build_profile
      load_assembly_preset
      load_selected_assembly
      build_assembly
      update_assembly
    ].each do |callback_name|
      assert_includes html, "'#{callback_name}'"
    end
  end
end
