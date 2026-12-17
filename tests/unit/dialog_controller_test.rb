# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'json'
require 'tmpdir'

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

VK_RIGHT = 39 unless defined?(VK_RIGHT)
VK_LEFT = 37 unless defined?(VK_LEFT)
VK_UP = 38 unless defined?(VK_UP)
CONSTRAIN_MODIFIER_KEY = 16 unless defined?(CONSTRAIN_MODIFIER_KEY)
GL_LINE_STRIP = 3 unless defined?(GL_LINE_STRIP)
SB_PROMPT = 0 unless defined?(SB_PROMPT)
SB_VCB_LABEL = 1 unless defined?(SB_VCB_LABEL)
SB_VCB_VALUE = 2 unless defined?(SB_VCB_VALUE)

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
  Face = Class.new unless const_defined?(:Face, false)
  Entities = Class.new unless const_defined?(:Entities, false)
  ComponentDefinition = Class.new unless const_defined?(:ComponentDefinition, false)

  unless const_defined?(:InputPoint, false)
    class InputPoint
      attr_reader :position

      def initialize(point = nil)
        @position = point
      end

      def clear
        @position = nil
      end

      def valid?
        !@position.nil?
      end

      alias display? valid?

      def tooltip
        valid? ? 'Endpoint' : ''
      end
    end
  end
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

  unless respond_to?(:openpanel)
    def self.openpanel(*_args)
      nil
    end
  end

  unless respond_to?(:savepanel)
    def self.savepanel(*_args)
      nil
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
  PresetStore = DevName::ProfileAssembly::Core::Library::PresetStore
  PathDrawTool = DevName::ProfileAssembly::UI::Tools::PathDrawTool
  PathError = DevName::ProfileAssembly::Core::Geometry::PathError
  GeometryError = DevName::ProfileAssembly::Core::Geometry::GeometryError

  FakeVertex = Struct.new(:position)
  FakeLoop = Struct.new(:vertices)

  class FakeFace < Sketchup::Face
    attr_reader :outer_loop, :loops

    def initialize(points, valid: true, holes: 0)
      @outer_loop = FakeLoop.new(points.map { |point| FakeVertex.new(point) })
      @loops = [@outer_loop] + Array.new(holes)
      @valid = valid
    end

    def valid?
      @valid
    end
  end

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
    attr_reader :definitions, :selected_tools

    def initialize(selection: [], definitions: [])
      @selection = selection
      @definitions = definitions
      @selected_tools = []
    end

    def select_tool(tool)
      @selected_tools << tool
      tool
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
    @preset_tmpdir = Dir.mktmpdir('dialog-controller-presets')
    @outside_tmpdirs = []
    @preset_store = PresetStore.new(base_dir: @preset_tmpdir)
    DialogController.close
    DialogController.preset_store = @preset_store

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
    DialogController.preset_store = nil
  ensure
    @restorers.reverse_each(&:call)
    FileUtils.rm_rf(@preset_tmpdir) if @preset_tmpdir && Dir.exist?(@preset_tmpdir)
    @outside_tmpdirs.each do |dir|
      FileUtils.rm_rf(dir) if dir && Dir.exist?(dir)
    end
  end

  def make_outside_tmpdir
    dir = Dir.mktmpdir('dialog-controller-outside')
    @outside_tmpdirs << dir
    dir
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

  def test_initial_payload_includes_user_presets_and_falls_back_on_store_error
    @preset_store.save('profile', 'My L-Angle', ProfileSpec.new(preset: 'l_angle', width_mm: 80, height_mm: 120))
    @preset_store.save('assembly', 'Custom Rail', AssemblySpec.preset('simple_railing'))

    dialog = open_ready_dialog
    payload = dialog.last_dispatch[:payload]

    assert_equal %w[skip overwrite rename], payload['preset_conflict_modes']
    assert_equal ['My L-Angle'], payload.dig('user_presets', 'profile').map { |item| item['name'] }
    assert_equal ['Custom Rail'], payload.dig('user_presets', 'assembly').map { |item| item['name'] }

    broken_store = Object.new
    broken_store.define_singleton_method(:list) { |_kind| raise PresetStore::LibraryError, 'Corrupt index' }
    DialogController.close
    DialogController.preset_store = broken_store

    reopened = open_ready_dialog
    fallback_payload = reopened.last_dispatch[:payload]
    assert_equal({ 'profile' => [], 'assembly' => [] }, fallback_payload['user_presets'])
  end

  def test_start_draw_path_profile_and_assembly_lifecycle_and_fail_fast_errors
    dialog = open_ready_dialog
    assert_empty @model.selected_tools

    # 1. Profile mode happy path & tool callbacks
    profile_hash = ProfileSpec.new(profile_name: 'Draw L', preset: 'l_angle', width_mm: 90, height_mm: 140).to_h
    dialog.trigger(
      'start_draw_path',
      JSON.generate({ mode: 'profile', spec: profile_hash, request_id: 11 })
    )
    assert_equal 1, @model.selected_tools.size
    profile_tool = @model.selected_tools.last
    assert_kind_of PathDrawTool, profile_tool

    start_msg = dialog.last_dispatch
    assert_equal 'onToolStatus', start_msg[:handler]
    assert start_msg[:payload]['ok']
    assert start_msg[:payload]['active']
    assert_equal 'active', start_msg[:payload]['status']
    assert_equal 'profile', start_msg[:payload]['mode']
    assert_equal 11, start_msg[:payload]['request_id']

    profile_result = {
      group: FakeGroup.new(name: 'Profile Assembly: Draw L', entity_id: 501),
      face_count: 16,
      edge_count: 24,
      closed: false
    }
    profile_tool.instance_variable_get(:@on_complete).call(profile_result)
    status_msg, build_msg = dialog.dispatches.last(2)
    assert_equal 'onToolStatus', status_msg[:handler]
    assert status_msg[:payload]['ok']
    assert_equal 'completed', status_msg[:payload]['status']
    assert_equal 11, status_msg[:payload]['request_id']
    assert_equal 'Profile Assembly: Draw L', status_msg[:payload]['group_name']

    assert_equal 'onBuildResult', build_msg[:handler]
    assert build_msg[:payload]['ok']
    assert_equal 'profile', build_msg[:payload]['mode']
    assert_equal 'draw_path', build_msg[:payload]['action']
    assert_equal 16, build_msg[:payload]['face_count']

    profile_tool.instance_variable_get(:@on_error).call('180-degree reversal in path is not supported.')
    err_tool_msg, err_build_msg = dialog.dispatches.last(2)
    assert_equal 'onToolStatus', err_tool_msg[:handler]
    refute err_tool_msg[:payload]['ok']
    assert_equal 'error', err_tool_msg[:payload]['status']
    assert_equal 11, err_tool_msg[:payload]['request_id']
    assert_equal 'onBuildResult', err_build_msg[:handler]
    refute err_build_msg[:payload]['ok']
    assert_equal 'draw_path', err_build_msg[:payload]['action']

    profile_tool.instance_variable_get(:@on_cancel).call(:escape)
    cancel_msg = dialog.last_dispatch
    assert_equal 'onToolStatus', cancel_msg[:handler]
    assert cancel_msg[:payload]['ok']
    refute cancel_msg[:payload]['active']
    assert_equal 'cancelled', cancel_msg[:payload]['status']
    assert_equal 'escape', cancel_msg[:payload]['reason']
    assert_equal 11, cancel_msg[:payload]['request_id']

    # 2. Assembly mode happy path
    asm_hash = AssemblySpec.preset('fence_panel').to_h
    dialog.trigger(
      'start_draw_path',
      JSON.generate({ mode: 'assembly', spec: asm_hash, request_id: 12 })
    )
    assert_equal 2, @model.selected_tools.size
    asm_tool = @model.selected_tools.last
    assert_kind_of PathDrawTool, asm_tool
    assert_equal 'assembly', dialog.last_dispatch[:payload]['mode']

    asm_tool.instance_variable_get(:@on_complete).call(
      group: FakeGroup.new(name: 'Assembly: Fence Panel', entity_id: 601),
      profile_count: 1,
      component_count: 3,
      span_count: 2,
      face_count: 48,
      closed: true,
      schema_version: '2.0'
    )
    asm_tool_msg, asm_build_msg = dialog.dispatches.last(2)
    assert_equal 'onToolStatus', asm_tool_msg[:handler]
    assert_equal 'completed', asm_tool_msg[:payload]['status']
    assert_equal 'assembly', asm_tool_msg[:payload]['mode']
    assert_equal 12, asm_tool_msg[:payload]['request_id']
    assert_equal 'onBuildResult', asm_build_msg[:handler]
    assert asm_build_msg[:payload]['ok']
    assert_equal 'assembly', asm_build_msg[:payload]['mode']
    assert_equal 'draw_path', asm_build_msg[:payload]['action']
    assert_equal '2.0', asm_build_msg[:payload]['schema_version']

    # 3. Fail-fast validation & missing model errors
    bad_cases = [
      JSON.generate({ mode: 'unknown', spec: profile_hash, request_id: 13 }),
      JSON.generate({ mode: 'profile', request_id: 14 }),
      JSON.generate({ mode: 'profile', spec: profile_hash.merge('width_mm' => -5), request_id: 15 }),
      JSON.generate({ mode: 'assembly', spec: { 'assembly_name' => 'Empty' }, request_id: 16 }),
      JSON.generate({ mode: 'profile', spec: profile_hash, extra: true }),
      '{bad_json'
    ]
    bad_cases.each do |payload|
      dialog.trigger('start_draw_path', payload)
      err = dialog.last_dispatch
      assert_equal 'onToolStatus', err[:handler]
      refute err[:payload]['ok']
      refute err[:payload]['active']
      assert_equal 'error', err[:payload]['status']
    end
    assert_equal 2, @model.selected_tools.size

    @model = nil
    dialog.trigger('start_draw_path', JSON.generate({ mode: 'profile', spec: profile_hash, request_id: 17 }))
    no_model_err = dialog.last_dispatch
    refute no_model_err[:payload]['ok']
    assert_equal 17, no_model_err[:payload]['request_id']

    # 4. Stale dialog isolation for tool callbacks after close/reopen
    @model = FakeModel.new
    dialog.simulate_window_x_close
    new_dialog = open_ready_dialog
    before = new_dialog.scripts.size
    profile_tool.instance_variable_get(:@on_complete).call(profile_result)
    profile_tool.instance_variable_get(:@on_cancel).call(:escape)
    profile_tool.instance_variable_get(:@on_error).call('late error')
    assert_equal before, new_dialog.scripts.size
  end

  def test_pick_face_profile_happy_path_and_fail_fast_errors
    dialog = open_ready_dialog
    l_face = FakeFace.new(
      [
        pt(0, 0, 0),
        pt(80, 0, 0),
        pt(80, 0, 10),
        pt(20, 0, 10),
        pt(20, 0, 50),
        pt(0, 0, 50)
      ]
    )
    @model = FakeModel.new(selection: [FakeEdge.new(pt(0, 0, 0), pt(100, 0, 0)), l_face])

    dialog.trigger('pick_face_profile')
    msg = dialog.last_dispatch
    assert_equal 'onFaceProfilePicked', msg[:handler]
    payload = msg[:payload]
    assert payload['ok']
    assert_nil payload['request_id']
    assert_in_delta 80.0, payload['width_mm'], 0.01
    assert_in_delta 50.0, payload['height_mm'], 0.01
    assert_equal 6, payload['vertex_count']
    assert_kind_of Integer, payload['vertex_count']
    spec = ProfileSpec.new(
      preset: 'custom',
      points_mm: payload['points_mm'],
      width_mm: payload['width_mm'],
      height_mm: payload['height_mm']
    )
    assert spec.valid?

    dialog.trigger('pick_face_profile', JSON.generate({ request_id: 33 }))
    req_msg = dialog.last_dispatch
    assert_equal 'onFaceProfilePicked', req_msg[:handler]
    assert req_msg[:payload]['ok']
    assert_equal 33, req_msg[:payload]['request_id']

    # Fail-fast cases
    hole_face = FakeFace.new([pt(0, 0, 0), pt(50, 0, 0), pt(50, 40, 0), pt(0, 40, 0)], holes: 1)
    [
      FakeModel.new(selection: []),
      FakeModel.new(selection: [l_face, FakeFace.new([pt(0, 0, 0), pt(40, 0, 0), pt(40, 40, 0)])]),
      FakeModel.new(selection: [hole_face]),
      nil
    ].each_with_index do |bad_model, idx|
      @model = bad_model
      dialog.trigger('pick_face_profile', JSON.generate({ request_id: 40 + idx }))
      err = dialog.last_dispatch
      assert_equal 'onFaceProfilePicked', err[:handler]
      refute err[:payload]['ok']
      assert_equal 40 + idx, err[:payload]['request_id']
      refute_empty err[:payload]['message']
    end

    @model = FakeModel.new(selection: [l_face])
    ['{bad_json', JSON.generate({ request_id: 'bad' }), JSON.generate({ extra: 1 })].each do |bad_req|
      dialog.trigger('pick_face_profile', bad_req)
      err = dialog.last_dispatch
      assert_equal 'onFaceProfilePicked', err[:handler]
      refute err[:payload]['ok']
    end
  end

  def test_user_preset_crud_callbacks_profile_and_assembly_via_tmpdir
    dialog = open_ready_dialog
    assert_equal File.expand_path(@preset_tmpdir), DialogController.preset_store.base_dir

    custom_profile = ProfileSpec.new(
      profile_name: 'Custom L <b>120</b>',
      preset: 'custom',
      points_mm: [[0, 0], [120, 0], [120, 25], [25, 25], [25, 100], [0, 100]],
      width_mm: 120.0,
      height_mm: 100.0
    ).to_h

    # Save profile preset
    dialog.trigger(
      'save_user_preset',
      JSON.generate({ kind: 'profile', name: 'Custom L <b>120</b>', spec: custom_profile, request_id: 101 })
    )
    save_msg = dialog.last_dispatch
    assert_equal 'onUserPresets', save_msg[:handler]
    assert save_msg[:payload]['ok']
    assert_equal 'save', save_msg[:payload]['action']
    assert_equal 'profile', save_msg[:payload]['kind']
    assert_equal 101, save_msg[:payload]['request_id']
    saved_id = save_msg[:payload].dig('saved', 'id')
    refute_empty saved_id
    assert_equal 'Custom L <b>120</b>', save_msg[:payload].dig('saved', 'name')
    assert_equal [saved_id], save_msg[:payload].dig('presets', 'profile').map { |item| item['id'] }

    # List presets
    dialog.trigger('list_user_presets', JSON.generate({ kind: 'profile', request_id: 102 }))
    list_msg = dialog.last_dispatch
    assert_equal 'onUserPresets', list_msg[:handler]
    assert list_msg[:payload]['ok']
    assert_equal 'list', list_msg[:payload]['action']
    assert_equal 102, list_msg[:payload]['request_id']
    assert_equal 1, list_msg[:payload].dig('presets', 'profile').size

    # Load profile preset by ID
    dialog.trigger(
      'load_user_preset',
      JSON.generate({ kind: 'profile', identifier: saved_id, request_id: 103 })
    )
    load_msg = dialog.last_dispatch
    assert_equal 'onUserPresetLoaded', load_msg[:handler]
    assert load_msg[:payload]['ok']
    assert_equal 'profile', load_msg[:payload]['kind']
    assert_equal 103, load_msg[:payload]['request_id']
    assert_equal 'custom', load_msg[:payload].dig('spec', 'preset')
    assert_equal [[0.0, 0.0], [120.0, 0.0], [120.0, 25.0], [25.0, 25.0], [25.0, 100.0], [0.0, 100.0]],
                 load_msg[:payload].dig('spec', 'points_mm')

    # Save & load assembly preset preserving optional profile_spec on non-custom span
    optional_profile = ProfileSpec.new(profile_name: 'Optional', preset: 'l_angle', width_mm: 40, height_mm: 60)
    asm_spec = AssemblySpec.new(
      assembly_name: 'Bridge Rail',
      component_members: [DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec.new(member_name: 'Post')],
      span_members: [
        DevName::ProfileAssembly::Core::Schema::SpanMemberSpec.new(
          member_name: 'Panel',
          span_type: 'panel',
          source_component_member: 'Post',
          profile_spec: optional_profile
        )
      ]
    ).to_h
    dialog.trigger(
      'save_user_preset',
      JSON.generate({ kind: 'assembly', name: 'Bridge Rail', spec: asm_spec, request_id: 104 })
    )
    asm_save = dialog.last_dispatch
    assert asm_save[:payload]['ok']
    asm_id = asm_save[:payload].dig('saved', 'id')

    dialog.trigger(
      'load_user_preset',
      JSON.generate({ kind: 'assembly', identifier: 'Bridge Rail', request_id: 105 })
    )
    asm_load = dialog.last_dispatch
    assert_equal 'onUserPresetLoaded', asm_load[:handler]
    assert asm_load[:payload]['ok']
    assert_equal optional_profile.to_h, asm_load[:payload].dig('spec', 'span_members', 0, 'profile_spec')

    # Delete profile preset & confirm missing after deletion
    dialog.trigger(
      'delete_user_preset',
      JSON.generate({ kind: 'profile', identifier: saved_id, request_id: 106 })
    )
    del_msg = dialog.last_dispatch
    assert_equal 'onUserPresets', del_msg[:handler]
    assert del_msg[:payload]['ok']
    assert_equal 'delete', del_msg[:payload]['action']
    assert del_msg[:payload]['deleted']
    assert_equal 106, del_msg[:payload]['request_id']
    assert_empty del_msg[:payload].dig('presets', 'profile')

    dialog.trigger(
      'load_user_preset',
      JSON.generate({ kind: 'profile', identifier: saved_id, request_id: 107 })
    )
    missing_msg = dialog.last_dispatch
    assert_equal 'onUserPresetLoaded', missing_msg[:handler]
    refute missing_msg[:payload]['ok']
    assert_nil missing_msg[:payload]['spec']
    assert_equal 107, missing_msg[:payload]['request_id']

    # Fail-fast & path traversal rejections
    dialog.trigger('save_user_preset', JSON.generate({ kind: 'invalid', name: 'X', spec: custom_profile, request_id: 108 }))
    refute dialog.last_dispatch[:payload]['ok']
    assert_equal 108, dialog.last_dispatch[:payload]['request_id']

    dialog.trigger('save_user_preset', JSON.generate({ kind: 'profile', name: '  ', spec: custom_profile, request_id: 109 }))
    refute dialog.last_dispatch[:payload]['ok']

    dialog.trigger(
      'save_user_preset',
      JSON.generate({ kind: 'profile', name: 'Bad', spec: custom_profile.merge('width_mm' => -1), request_id: 110 })
    )
    refute dialog.last_dispatch[:payload]['ok']

    dialog.trigger('load_user_preset', JSON.generate({ kind: 'assembly', identifier: '../outside', request_id: 111 }))
    refute dialog.last_dispatch[:payload]['ok']

    dialog.trigger('delete_user_preset', JSON.generate({ kind: 'assembly', identifier: '../outside', request_id: 112 }))
    refute dialog.last_dispatch[:payload]['ok']
    refute dialog.last_dispatch[:payload]['deleted']
    assert_equal [asm_id], @preset_store.list('assembly').map { |item| item[:id] }
  end

  def test_export_and_import_user_presets_with_native_panel_stubs
    dialog = open_ready_dialog
    outside_dir = make_outside_tmpdir
    export_path = File.join(outside_dir, 'exported_presets.json')

    @preset_store.save('profile', 'Corner Curb', ProfileSpec.new(profile_name: 'Corner Curb', width_mm: 75, height_mm: 150))
    @preset_store.save('assembly', 'Yard Railing', AssemblySpec.preset('simple_railing'))

    # 1. Export cancel (nil and empty string)
    [nil, '   '].each_with_index do |cancel_val, idx|
      stub_singleton(::UI, :savepanel) { |*_args| cancel_val }
      dialog.trigger('export_user_presets', JSON.generate({ request_id: 200 + idx }))
      msg = dialog.last_dispatch
      assert_equal 'onLibraryActionResult', msg[:handler]
      assert msg[:payload]['ok']
      assert_equal 'export', msg[:payload]['action']
      assert msg[:payload]['cancelled']
      assert_equal 200 + idx, msg[:payload]['request_id']
    end

    # 2. Export happy path
    savepanel_args = []
    stub_singleton(::UI, :savepanel) do |*args|
      savepanel_args << args
      export_path
    end
    dialog.trigger('export_user_presets', JSON.generate({ request_id: 202 }))
    exp_msg = dialog.last_dispatch
    assert_equal 'onLibraryActionResult', exp_msg[:handler]
    assert exp_msg[:payload]['ok']
    refute exp_msg[:payload]['cancelled']
    assert_equal export_path, exp_msg[:payload]['path']
    assert_equal 1, exp_msg[:payload]['profile_count']
    assert_equal 1, exp_msg[:payload]['assembly_count']
    assert_equal 202, exp_msg[:payload]['request_id']
    assert_equal [['Export Profile Assembly Presets', '', 'profile_assembly_presets.json']], savepanel_args
    assert File.exist?(export_path)

    # 3. Import fail-fast invalid on_conflict before opening native dialog
    openpanel_calls = 0
    stub_singleton(::UI, :openpanel) do |*_args|
      openpanel_calls += 1
      export_path
    end
    dialog.trigger('import_user_presets', JSON.generate({ on_conflict: 'explode', request_id: 203 }))
    bad_mode_msg = dialog.last_dispatch
    assert_equal 'onLibraryActionResult', bad_mode_msg[:handler]
    refute bad_mode_msg[:payload]['ok']
    assert_equal 203, bad_mode_msg[:payload]['request_id']
    assert_equal 0, openpanel_calls

    # 4. Import cancel
    stub_singleton(::UI, :openpanel) { |*_args| nil }
    dialog.trigger('import_user_presets', JSON.generate({ on_conflict: 'skip', request_id: 204 }))
    imp_cancel = dialog.last_dispatch
    assert imp_cancel[:payload]['ok']
    assert imp_cancel[:payload]['cancelled']
    assert_equal 'import', imp_cancel[:payload]['action']

    # 5. Import skip -> rename -> overwrite
    openpanel_args = []
    stub_singleton(::UI, :openpanel) do |*args|
      openpanel_args << args
      export_path
    end

    dialog.trigger('import_user_presets', JSON.generate({ on_conflict: 'skip', request_id: 205 }))
    refresh_msg, skip_msg = dialog.dispatches.last(2)
    assert_equal 'onUserPresets', refresh_msg[:handler]
    assert_equal 'import_refresh', refresh_msg[:payload]['action']
    assert_nil refresh_msg[:payload]['request_id']
    assert_equal 'onLibraryActionResult', skip_msg[:handler]
    assert skip_msg[:payload]['ok']
    refute skip_msg[:payload]['cancelled']
    assert_equal 2, skip_msg[:payload].dig('summary', 'skipped')
    assert_equal [['Import Profile Assembly Presets', '', 'JSON Files|*.json||']], openpanel_args

    dialog.trigger('import_user_presets', JSON.generate({ on_conflict: 'rename', request_id: 206 }))
    rename_refresh, rename_msg = dialog.dispatches.last(2)
    assert_equal 'onUserPresets', rename_refresh[:handler]
    assert_equal 2, rename_msg[:payload].dig('summary', 'renamed')
    assert_equal 2, rename_refresh[:payload].dig('presets', 'profile').size
    assert_equal 2, rename_refresh[:payload].dig('presets', 'assembly').size

    dialog.trigger('import_user_presets', JSON.generate({ on_conflict: 'overwrite', request_id: 207 }))
    _ow_refresh, ow_msg = dialog.dispatches.last(2)
    assert ow_msg[:payload]['ok']
    assert_equal 2, ow_msg[:payload].dig('summary', 'overwritten')

    # 6. Import corrupt bundle JSON
    corrupt_path = File.join(outside_dir, 'corrupt.json')
    File.write(corrupt_path, '{broken_json')
    stub_singleton(::UI, :openpanel) { |*_args| corrupt_path }
    dialog.trigger('import_user_presets', JSON.generate({ on_conflict: 'skip', request_id: 208 }))
    corrupt_msg = dialog.last_dispatch
    assert_equal 'onLibraryActionResult', corrupt_msg[:handler]
    refute corrupt_msg[:payload]['ok']
    refute corrupt_msg[:payload]['cancelled']
    assert_equal 208, corrupt_msg[:payload]['request_id']
  end

  def test_stale_dialog_and_pre_ready_block_all_m3_callbacks
    d1 = DialogController.show
    panel_calls = 0
    stub_singleton(::UI, :openpanel) { |*_args| panel_calls += 1; nil }
    stub_singleton(::UI, :savepanel) { |*_args| panel_calls += 1; nil }

    profile_hash = ProfileSpec.new.to_h
    trigger_all_m3 = lambda do |target_dialog|
      target_dialog.trigger('start_draw_path', JSON.generate({ mode: 'profile', spec: profile_hash, request_id: 1 }))
      target_dialog.trigger('pick_face_profile', JSON.generate({ request_id: 2 }))
      target_dialog.trigger('list_user_presets', JSON.generate({ kind: 'profile', request_id: 3 }))
      target_dialog.trigger(
        'save_user_preset',
        JSON.generate({ kind: 'profile', name: 'Blocked', spec: profile_hash, request_id: 4 })
      )
      target_dialog.trigger('load_user_preset', JSON.generate({ kind: 'profile', identifier: 'blocked', request_id: 5 }))
      target_dialog.trigger('delete_user_preset', JSON.generate({ kind: 'profile', identifier: 'blocked', request_id: 6 }))
      target_dialog.trigger('export_user_presets', JSON.generate({ request_id: 7 }))
      target_dialog.trigger('import_user_presets', JSON.generate({ on_conflict: 'skip', request_id: 8 }))
    end

    # Pre-ready blocked
    trigger_all_m3.call(d1)
    assert_empty d1.scripts
    assert_empty @model.selected_tools
    assert_equal 0, panel_calls
    assert_empty @preset_store.list('profile')

    # Stale dialog blocked after close + reopen
    d1.simulate_window_x_close
    d2 = open_ready_dialog
    before = d2.scripts.size
    trigger_all_m3.call(d1)
    assert_equal before, d2.scripts.size
    assert_empty d1.scripts
    assert_empty @model.selected_tools
    assert_equal 0, panel_calls
    assert_empty @preset_store.list('profile')
  end

  def test_dialog_html_exposes_m3_callbacks_controls_and_security_guards
    html_path = File.expand_path('../../src/dev_profile_assembly/ui/dialog.html', __dir__)
    html = File.read(html_path, encoding: 'UTF-8')

    %w[
      start_draw_path
      pick_face_profile
      list_user_presets
      save_user_preset
      load_user_preset
      delete_user_preset
      export_user_presets
      import_user_presets
    ].each do |callback_name|
      assert_includes html, "'#{callback_name}'"
    end

    %w[
      pickFaceBtn
      drawProfilePathBtn
      drawAsmPathBtn
      toolStatusRow
      toolStatus
      userPresetLibraryCard
      libraryKindBadge
      refreshUserPresetsBtn
      userPresetName
      saveUserPresetBtn
      userPresetSelect
      loadUserPresetBtn
      deleteUserPresetBtn
      importConflictMode
      importPresetsBtn
      exportPresetsBtn
      libraryStatus
    ].each do |dom_id|
      assert_includes html, "id=\"#{dom_id}\""
    end

    assert_includes html, 'new Map('
    assert_includes html, 'new Set('
    assert_includes html, 'Object.prototype.hasOwnProperty.call'
    assert_includes html, 'window.sketchup[callbackName]'
  end
end
