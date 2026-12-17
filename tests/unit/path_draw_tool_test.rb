# frozen_string_literal: true

require 'minitest/autorun'

module DevName
  module ProfileAssembly
    # Ruby 3.2's module wrapper keeps both the tool and its API doubles local.
    # No changes to Object, String, Numeric, or the other tests' SketchUp classes.
    module PathDrawTestHost
      SB_PROMPT, SB_VCB_LABEL, SB_VCB_VALUE = :prompt, :label, :value
      GL_LINE_STRIP = :line_strip
      VK_RIGHT, VK_LEFT, VK_UP, CONSTRAIN_MODIFIER_KEY = 39, 37, 38, 16

      Length = Struct.new(:to_f) do
        def to_s
          "#{to_f} in"
        end
      end

      class Measurement < String
        def to_l
          Length.new(Float(self))
        end
      end

      module Geom
        Vector3d = Struct.new(:x, :y, :z) do
          def dot(other)
            x * other.x + y * other.y + z * other.z
          end

          def length
            Math.sqrt(dot(self))
          end

          def valid?
            length.positive?
          end
        end

        Point3d = Struct.new(:x, :y, :z) do
          def -(other)
            Vector3d.new(x - other.x, y - other.y, z - other.z)
          end

          def distance(other)
            Length.new((self - other).length)
          end

          def offset(vector, distance = vector.length)
            raise ArgumentError unless vector.valid?

            scale = distance.to_f / vector.length
            Point3d.new(x + vector.x * scale, y + vector.y * scale, z + vector.z * scale)
          end

          def project_to_line(line)
            origin, axis = line
            origin.offset(axis, (self - origin).dot(axis))
          end
        end

        class BoundingBox
          attr_reader :points

          def initialize
            @points = []
          end

          def add(points)
            @points.concat([points].flatten)
            self
          end
        end
      end

      X_AXIS = Geom::Vector3d.new(1, 0, 0)
      Y_AXIS = Geom::Vector3d.new(0, 1, 0)
      Z_AXIS = Geom::Vector3d.new(0, 0, 1)

      module Sketchup
        class << self
          attr_accessor :active_model

          def require(path)
            Kernel.load File.expand_path("../../src/#{path}.rb", __dir__), PathDrawTestHost
          end

          def set_status_text(text, slot)
            active_model.status[slot] = text
          end
        end

        class InputPoint
          attr_reader :position

          def initialize(point = nil)
            @position = point
          end

          def clear
            @position = nil
          end

          def pick(view, x, y, anchor = nil)
            view.picks << [x, y, anchor&.position]
            changed = @position != view.target
            @position = view.target
            valid? && changed
          end

          def valid?
            !@position.nil?
          end

          alias display? valid?

          def tooltip
            valid? ? 'Endpoint' : ''
          end

          def draw(view)
            view.input_markers << position
          end
        end

        class View
          attr_reader :model, :picks, :locks, :invalidations, :lines, :markers, :input_markers
          attr_accessor :target, :tooltip, :drawing_color, :line_width

          def initialize(model)
            @model = model
            @picks, @locks, @lines, @markers, @input_markers = [], [], [], [], []
            @invalidations = 0
          end

          def invalidate
            @invalidations += 1
          end

          def lock_inference(*inputs)
            @locks << inputs.map(&:position)
          end

          def screen_coords(point)
            Geom::Point3d.new(point.x * 10, point.y * 10, 0)
          end

          def draw(primitive, points)
            @lines << [primitive, points.dup]
          end

          def draw_points(points, size, style, color)
            @markers << [points.dup, size, style, color]
          end
        end

        # No entities or transaction API. Only a builder can record a build.
        class Model
          attr_reader :active_view, :status, :calls
          attr_accessor :failure

          def initialize
            @active_view = View.new(self)
            @status, @calls = {}, []
          end

          def build(mode, path, spec)
            @calls << [mode, path, spec]
            raise failure if failure

            { group: :built, closed: path.closed }
          end
        end
      end

      Sketchup.require 'dev_profile_assembly/core/geometry/path_extractor'
      module DevName::ProfileAssembly::Core::Geometry::MiterSweep
        def self.build(model, path, spec)
          model.build(:profile, path, spec)
        end
      end

      module DevName::ProfileAssembly::Core::AssemblyBuilder
        def self.build_from_path(model, path, spec)
          model.build(:assembly, path, spec)
        end
      end

      Sketchup.require 'dev_profile_assembly/ui/tools/path_draw_tool'
    end
  end
end

class DevName::ProfileAssembly::PathDrawToolTest < Minitest::Test
  Host = DevName::ProfileAssembly::PathDrawTestHost
  Core = Host::DevName::ProfileAssembly::Core
  Tool = Host::DevName::ProfileAssembly::UI::Tools::PathDrawTool
  Point = Host::Geom::Point3d
  A = Point.new(0, 0, 0)
  B = Point.new(10, 0, 0)
  C = Point.new(10, 10, 5)

  def setup
    @model = Host::Sketchup.active_model = Host::Sketchup::Model.new
    @view = @model.active_view
    @profile = Core::Schema::ProfileSpec.new
    @assembly = Core::Schema::AssemblySpec.preset('simple_railing')
    @completed, @cancelled, @errors = [], [], []
    @tool = tool_for(:profile, @profile)
  end

  def teardown
    Host::Sketchup.active_model = nil
  end

  def test_validates_mode_type_and_schema_before_activation
    [:profile, 'profile'].each { |mode| assert_instance_of Tool, tool_for(mode, @profile) }
    [:assembly, 'assembly'].each { |mode| assert_instance_of Tool, tool_for(mode, @assembly) }
    [[:other, @profile], [nil, @profile], ['profile', @assembly], [:assembly, @profile],
     [:profile, nil], ['assembly', {}]].each do |mode, spec|
      assert_raises(ArgumentError) { tool_for(mode, spec) }
    end
    assert_raises(Core::Schema::ProfileSpec::ValidationError) do
      tool_for(:profile, Core::Schema::ProfileSpec.new(width_mm: 0))
    end
    assert_raises(Core::Schema::AssemblySpec::ValidationError) do
      tool_for(:assembly, Core::Schema::AssemblySpec.new)
    end
    assert_empty @model.calls
  end

  def test_status_and_pick_use_the_current_anchor_even_when_pick_returns_false
    assert @tool.enableVCB?
    @tool.activate
    assert_status(/first/i, '')
    assert_equal 1, @view.invalidations
    move(A)
    assert_equal 'Endpoint', @view.tooltip
    assert_equal [0, 0, nil], @view.picks.last
    click(A)
    assert_status(/next/i, '')
    move(Point.new(0, 3, 4))
    assert_equal [0, 30, A], @view.picks.last
    assert_status(/next/i, '5.0 in')
    @model.status.clear
    @tool.resume(@view)
    assert_status(/next/i, '5.0 in')
    assert_equal 5, @view.invalidations
    @view.target = nil
    @tool.onMouseMove(0, 42, 42, @view)
    @tool.onLButtonDown(0, 42, 42, @view)
    assert_status(/next/i, '')
    assert_equal [A], @tool.getExtents.points
    assert_empty @errors
  end

  def test_enter_commits_only_placed_profile_points_and_resets
    @tool.onReturn(@view)
    click(A)
    @tool.onReturn(@view)
    assert_empty @model.calls
    assert_equal 2, @errors.size
    click(B)
    move(C)
    assert_empty @model.calls
    @tool.onReturn(@view)
    assert_build(:profile, @profile, [A, B], false)
    assert_empty @tool.getExtents.points
    assert_empty @view.locks.last
    assert_status(/first/i, '')
  end

  def test_double_click_uses_first_down_only_and_routes_assembly
    @tool = tool_for('assembly', @assembly)
    click(A)
    @tool.onLButtonDoubleClick(0, 0, 0, @view)
    assert_empty @model.calls
    click(B)
    click(C)
    click(C)
    @tool.onLButtonDoubleClick(0, 101, 101, @view)
    assert_build(:assembly, @assembly, [A, B, C], false)
    assert_empty @errors
  end

  def test_close_at_inch_tolerance_without_repeating_first_point
    click(A)
    click(B)
    click(A)
    assert_empty @model.calls
    assert_equal [A, B], @tool.getExtents.points.uniq
    click(C)
    @view.target = Point.new(0, 0, 0.001)
    @tool.onLButtonDown(0, 50, 50, @view)
    @tool.onLButtonDoubleClick(0, 50, 50, @view)
    assert_build(:profile, @profile, [A, B, C], true)
    assert_empty @view.locks.last
  end

  def test_screen_snap_previews_and_builds_the_same_closed_assembly
    @tool = tool_for(:assembly, @assembly)
    [A, B, C].each { |point| click(point) }
    move(Point.new(0.4, 0.3, 23))
    assert_status(/close/i, '15.0 in')
    assert_match(/close/i, @view.tooltip)
    assert_empty @view.lines
    assert_empty @view.markers
    @tool.draw(@view)
    assert_equal [[:line_strip, [A, B, C]], [:line_strip, [C, A]]], @view.lines
    assert_equal [A], @view.markers.last.first
    assert_operator @view.markers.last[1], :>, @view.markers.first[1]
    assert_empty @model.calls
    @tool.onLButtonDown(0, 4, 3, @view)
    assert_build(:assembly, @assembly, [A, B, C], true)
    assert_empty @errors
  end

  def test_preview_and_extents_include_hover_but_never_edit_the_model
    move(A)
    assert_equal [A], @tool.getExtents.points
    click(A)
    click(B)
    move(C)
    bounds = @tool.getExtents
    assert_instance_of Host::Geom::BoundingBox, bounds
    assert_equal [A, B, C], bounds.points
    assert_empty @view.lines
    assert_empty @view.markers
    assert_empty @view.input_markers
    @tool.draw(@view)
    assert_equal [[:line_strip, [A, B]], [:line_strip, [B, C]]], @view.lines
    assert_equal [[A, B], [C]], @view.markers.map(&:first)
    assert_equal [C], @view.input_markers
    assert_empty @model.calls
    assert_empty @errors
  end

  def test_vcb_rejects_bad_lengths_and_missing_direction_without_losing_the_path
    enter_length('4')
    assert_status(/first/i, '')
    click(A)
    enter_length('4')
    assert_status(/axis/i, '')
    move(B)
    ['not a length', '0', '-1', '0.001', '1e999'].each do |text|
      before = @view.invalidations
      enter_length(text)
      assert_equal before + 1, @view.invalidations
      assert_match(/length/i, @errors.last)
      assert_equal @errors.last, @model.status[:prompt]
      assert_equal [A, B], @tool.getExtents.points
    end
    assert_equal 7, @errors.size
    assert_empty @model.calls
    enter_length('0.002')
    @tool.onReturn(@view)
    assert_build(:profile, @profile, [A, Point.new(0.002, 0, 0)], false)
  end

  def test_vcb_offsets_along_3d_hover_and_releases_shift_after_placement
    click(B)
    move(Point.new(10, 3, -4))
    key_down(Host::CONSTRAIN_MODIFIER_KEY)
    assert_equal [B, Point.new(10, 3, -4)], @view.locks.last
    before = @view.invalidations
    enter_length('10')
    assert_equal before + 1, @view.invalidations
    assert_empty @view.locks.last
    assert_status(/next/i, '')
    endpoint = Point.new(10, 6, -8)
    move(C)
    assert_equal endpoint, @view.picks.last.last
    @tool.onReturn(@view)
    assert_build(:profile, @profile, [B, endpoint], false)
    assert_empty @errors
  end

  def test_arrow_keys_toggle_without_repeating_and_unhandled_keys_reach_sketchup
    refute key_down(65)
    refute key_down(13)
    click(B)
    { Host::VK_RIGHT => Point.new(11, 0, 0), Host::VK_LEFT => Point.new(10, 1, 0),
      Host::VK_UP => Point.new(10, 0, 1) }.each do |key, endpoint|
      before = @view.invalidations
      assert key_down(key)
      assert_equal before + 1, @view.invalidations
      assert_equal [B, endpoint], @view.locks.last
      assert key_down(key, 2)
      assert_equal [B, endpoint], @view.locks.last
      assert key_down(key)
      assert_empty @view.locks.last
    end
    assert_empty @errors
  end

  def test_locked_axis_projects_clicks_and_uses_signed_hover_or_positive_axis_for_vcb
    click(A)
    key_down(Host::VK_UP)
    enter_length('3')
    assert_empty @view.locks.last
    move(Point.new(-10, 20, 10))
    key_down(Host::VK_RIGHT)
    assert_status(/next/i, '10.0 in')
    assert_equal Point.new(-10, 0, 3), @tool.getExtents.points.last
    enter_length('7')
    assert_empty @view.locks.last
    key_down(Host::VK_LEFT)
    click(Point.new(19, 6, 8))
    assert_empty @view.locks.last
    @tool.onReturn(@view)
    assert_build(:profile, @profile, [A, Point.new(0, 0, 3), Point.new(-7, 0, 3), Point.new(-7, 6, 3)], false)
    assert_empty @errors
  end

  def test_shift_locks_hover_until_key_up_and_does_not_cancel_an_arrow_lock
    move(A)
    key_down(Host::CONSTRAIN_MODIFIER_KEY)
    assert_equal [A], @view.locks.last
    click(A)
    assert_empty @view.locks.last
    move(B)
    key_down(Host::CONSTRAIN_MODIFIER_KEY)
    assert_equal [A, B], @view.locks.last
    before = @view.invalidations
    assert @tool.onKeyUp(Host::CONSTRAIN_MODIFIER_KEY, 1, 0, @view)
    assert_equal before + 1, @view.invalidations
    assert_empty @view.locks.last
    key_down(Host::VK_RIGHT)
    key_down(Host::CONSTRAIN_MODIFIER_KEY)
    @tool.onKeyUp(Host::CONSTRAIN_MODIFIER_KEY, 1, 0, @view)
    assert_equal [A, Point.new(1, 0, 0)], @view.locks.last
    assert_empty @errors
  end

  def test_backspace_reanchors_and_removes_the_last_point_safely
    [A, B, C].each { |point| click(point) }
    key_down(Host::VK_UP)
    assert key_down(8)
    assert_empty @view.locks.last
    assert_equal [A, B], @tool.getExtents.points
    move(C)
    assert_equal B, @view.picks.last.last
    3.times { key_down(8) }
    assert_empty @tool.getExtents.points
    assert_status(/first/i, '')
    move(A)
    assert_nil @view.picks.last.last
    assert_empty @model.calls
    assert_empty @errors
  end

  def test_escape_and_native_cancellation_clear_without_building
    [0, 1, 2, 99, :key].each do |reason|
      click(A)
      click(B)
      key_down(Host::VK_UP)
      before = @view.invalidations
      reason == :key ? key_down(27) : @tool.onCancel(reason, @view)
      assert_equal before + 1, @view.invalidations
      assert_empty @tool.getExtents.points
      assert_empty @view.locks.last
      assert_status(/first/i, '')
    end
    assert_equal [:escape, :reselect, :undo, :cancel, :escape], @cancelled
    assert_empty @model.calls
    assert_empty @errors
  end

  def test_suspend_keeps_placed_points_and_deactivate_releases_inference
    click(A)
    click(B)
    key_down(Host::VK_UP)
    move(C)
    before = @view.invalidations
    @tool.suspend(@view)
    assert_equal before + 1, @view.invalidations
    assert_empty @view.locks.last
    assert_equal [A, B], @tool.getExtents.points
    @tool.resume(@view)
    assert_status(/next/i, '')
    move(C)
    assert_equal B, @view.picks.last.last
    key_down(Host::CONSTRAIN_MODIFIER_KEY)
    before = @view.invalidations
    @tool.deactivate(@view)
    assert_equal before + 1, @view.invalidations
    assert_empty @view.locks.last
    assert_empty @tool.getExtents.points
    assert_empty @cancelled
    assert_empty @model.calls
    assert_empty @errors
  end

  def test_failed_build_preserves_editable_points_and_reports_once
    [A, B, C].each { |point| click(point) }
    key_down(Host::VK_LEFT)
    @model.failure = ArgumentError.new('Invalid corner.')
    @tool.onReturn(@view)
    assert_equal ['Invalid corner.'], @errors
    assert_status(/Invalid corner/, '')
    assert_empty @completed
    assert_empty @view.locks.last
    assert_equal [A, B, C], @tool.getExtents.points
    @model.failure = nil
    key_down(8)
    @tool.onReturn(@view)
    assert_equal [[A, B, C], [A, B]], @model.calls.map { |_, path, _| path.points }
    assert_equal [{ group: :built, closed: false }], @completed
  end

  def test_double_click_after_failed_loop_does_not_build_an_open_path
    @tool = tool_for(:assembly, @assembly)
    [A, B, C].each { |point| click(point) }
    @model.failure = RuntimeError.new('Closed paths do not support setbacks.')
    click(A)
    @model.failure = nil
    @tool.onLButtonDoubleClick(0, 0, 0, @view)
    assert_equal [true], @model.calls.map { |_, path, _| path.closed }
    assert_empty @completed
    assert_equal ['Closed paths do not support setbacks.'], @errors
    assert_equal [A, B, C], @tool.getExtents.points
    @tool.onReturn(@view)
    assert_equal [{ group: :built, closed: false }], @completed
  end

  def test_vcb_cannot_reuse_stale_hover_after_a_pick_failure
    click(A)
    move(B)
    def @view.target
      raise 'Pick failed.'
    end
    @tool.onMouseMove(0, 3, 4, @view)
    assert_equal ['Pick failed.'], @errors
    enter_length('4')
    assert_equal [A], @tool.getExtents.points
    assert_status(/axis/i, '')
  end

  def test_pick_draw_and_callback_errors_do_not_escape_or_repeat_a_successful_build
    click(A)
    click(B)
    def @view.draw(*)
      raise 'Preview unavailable.'
    end
    @tool.draw(@view)
    assert_equal ['Preview unavailable.'], @errors
    def @view.target
      raise 'Pick failed.'
    end
    @tool.onMouseMove(0, 0, 0, @view)
    @tool.onLButtonDown(0, 0, 0, @view)
    assert_equal ['Pick failed.', 'Pick failed.'], @errors.last(2)

    @tool = Tool.new(mode: 'profile', spec: @profile, on_complete: ->(_) { raise 'Dialog closed.' },
                     on_error: @errors.method(:<<))
    @view.singleton_class.remove_method(:target)
    click(A)
    click(B)
    @tool.onReturn(@view)
    assert_equal 'Dialog closed.', @errors.last
    assert_empty @tool.getExtents.points
    @tool.onReturn(@view)
    assert_equal 1, @model.calls.size
  end

  def test_optional_callbacks_are_not_required
    @tool = Tool.new(mode: :assembly, spec: @assembly)
    @tool.onCancel(0, @view)
    enter_length('invalid')
    assert_status(/length/i, '')
    click(A)
    click(B)
    @tool.onReturn(@view)
    assert_equal 1, @model.calls.size
    assert_empty @tool.getExtents.points
  end

  private

  def key_down(key, repeat = 1)
    @tool.onKeyDown(key, repeat, 0, @view)
  end

  def enter_length(text)
    @tool.onUserText(Host::Measurement.new(text), @view)
  end

  def tool_for(mode, spec)
    Tool.new(mode: mode, spec: spec, on_complete: @completed.method(:<<),
             on_cancel: @cancelled.method(:<<), on_error: @errors.method(:<<))
  end

  def move(point)
    @view.target = point
    screen = @view.screen_coords(point)
    @tool.onMouseMove(0, screen.x, screen.y, @view)
  end

  def click(point)
    @view.target = point
    screen = @view.screen_coords(point)
    @tool.onLButtonDown(0, screen.x, screen.y, @view)
  end

  def assert_status(pattern, value)
    assert_match pattern, @model.status[:prompt]
    assert_equal 'Length', @model.status[:label]
    assert_equal value, @model.status[:value]
  end

  def assert_build(mode, spec, points, closed)
    assert_equal 1, @model.calls.size
    actual_mode, path, actual_spec = @model.calls.first
    assert_equal mode, actual_mode
    assert_same spec, actual_spec
    assert_instance_of Core::Geometry::PathData, path
    assert_equal points, path.points
    assert_equal closed, path.closed
    assert_equal(closed ? points.size : points.size - 1, path.segment_count)
    assert_equal [{ group: :built, closed: closed }], @completed
  end
end
