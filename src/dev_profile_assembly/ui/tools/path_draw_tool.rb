# frozen_string_literal: true

module DevName
  module ProfileAssembly
    Sketchup.require 'dev_profile_assembly/core/schema/profile_spec' unless defined?(Core::Schema::ProfileSpec)
    Sketchup.require 'dev_profile_assembly/core/schema/assembly_spec' unless defined?(Core::Schema::AssemblySpec)
    Sketchup.require 'dev_profile_assembly/core/geometry/path_extractor' unless defined?(Core::Geometry::PathData)
    Sketchup.require 'dev_profile_assembly/core/geometry/miter_sweep' unless defined?(Core::Geometry::MiterSweep)
    Sketchup.require 'dev_profile_assembly/core/assembly_builder' unless defined?(Core::AssemblyBuilder)

    module UI
      module Tools
        # Keep the path in memory until a builder takes ownership of the undo operation.
        class PathDrawTool
          TOLERANCE_IN = 0.001
          SNAP_PIXELS = 6
          AXES = { VK_RIGHT => X_AXIS, VK_LEFT => Y_AXIS, VK_UP => Z_AXIS }.freeze
          CANCEL_REASONS = { 0 => :escape, 1 => :reselect, 2 => :undo }.freeze

          def initialize(mode:, spec:, on_complete: nil, on_cancel: nil, on_error: nil)
            case mode
            when :profile, 'profile'
              raise ArgumentError, 'Expected a ProfileSpec.' unless spec.is_a?(Core::Schema::ProfileSpec)

              @mode = :profile
            when :assembly, 'assembly'
              raise ArgumentError, 'Expected an AssemblySpec.' unless spec.is_a?(Core::Schema::AssemblySpec)

              @mode = :assembly
            else
              raise ArgumentError, 'Expected profile or assembly mode.'
            end
            spec.validate!
            @spec = spec
            @on_complete = on_complete
            @on_cancel = on_cancel
            @on_error = on_error
            @points = []
            @ip_hover = Sketchup::InputPoint.new
          end

          def enableVCB?
            true
          end

          def activate
            resume(Sketchup.active_model.active_view)
          end

          def resume(view)
            update(view)
          end

          def suspend(view)
            reset_inference(view)
          rescue StandardError => e
            report_error(e.message)
          ensure
            view.invalidate
          end

          def deactivate(view)
            reset(view)
          rescue StandardError => e
            report_error(e.message)
          ensure
            view.invalidate
          end

          def onCancel(reason, view)
            update(view) do
              reset(view)
              @on_cancel&.call(CANCEL_REASONS.fetch(reason, :cancel))
            end
          end

          def onMouseMove(_flags, x, y, view)
            update(view) { pick(view, x, y) }
          end

          def onLButtonDown(_flags, x, y, view)
            update(view) do
              @click_accepted = false
              pick(view, x, y)
              next unless @hover

              place(view, @hover)
              @click_accepted = true
            end
          end

          def onLButtonDoubleClick(_flags, _x, _y, view)
            # Never retry a failed loop as an open path on the second click.
            onReturn(view) if @click_accepted && @points.size >= 2
          end

          def onReturn(view)
            update(view) do
              raise ArgumentError, 'Pick at least two points to finish the path.' if @points.size < 2

              commit(view, closed: false)
            end
          end

          def onUserText(text, view)
            update(view) do
              length = begin
                text.to_l.to_f
              rescue ArgumentError
                raise ArgumentError, 'Enter a valid length.'
              end
              unless length.finite? && length > TOLERANCE_IN
                raise ArgumentError, 'Length must be greater than 0.001 inches.'
              end
              raise ArgumentError, 'Pick the first point before entering a length.' if @points.empty?

              direction = @hover - @points.last if @hover
              direction = @axis unless direction&.valid?
              raise ArgumentError, 'Move the cursor or lock an axis first.' unless direction&.valid?

              place(view, @points.last.offset(direction, length))
            end
          end

          def onKeyDown(key, repeat, _flags, view)
            case key
            when 8, 127 # Backspace
              update(view) do
                @points.pop
                reset_inference(view)
              end
            when 27 # Consume Esc so SketchUp does not send a second onCancel.
              onCancel(0, view) if repeat <= 1
            when CONSTRAIN_MODIFIER_KEY
              update(view) { lock_shift(view) } if repeat <= 1
            when *AXES.keys
              update(view) { toggle_axis(view, AXES.fetch(key)) } if repeat <= 1
            else
              return false
            end
            true
          end

          def onKeyUp(key, _repeat, _flags, view)
            return false unless key == CONSTRAIN_MODIFIER_KEY && @shift_locked

            update(view) { unlock(view) }
            true
          end

          def draw(view)
            unless @points.empty?
              view.line_width = 2
              view.drawing_color = 'Navy'
              view.draw(GL_LINE_STRIP, @points) if @points.size >= 2
              view.draw_points(@points, 6, 2, 'Navy')
            end
            return unless @hover

            closing = closing?(@hover)
            color = closing ? 'Green' : 'OrangeRed'
            if @points.last && !near?(@points.last, @hover)
              view.drawing_color = color
              view.draw(GL_LINE_STRIP, [@points.last, @hover])
            end
            view.draw_points([@hover], closing ? 14 : 8, 1, color)
            @ip_hover.draw(view) if !closing && @ip_hover.display?
          rescue StandardError => e
            report_error(e.message)
          end

          def getExtents
            bounds = Geom::BoundingBox.new
            bounds.add(@points) unless @points.empty?
            bounds.add(@hover) if @hover
            bounds
          rescue StandardError => e
            report_error(e.message)
            bounds
          end

          private

          def update(view)
            yield if block_given?
            value = @hover && @points.last ? @points.last.distance(@hover).to_s : ''
            set_status(prompt, value)
          rescue StandardError => e
            report_error(e.message)
          ensure
            view.invalidate
          end

          def prompt
            return 'Click the first path point.' if @points.empty?
            return 'Click to close the path.' if @hover && closing?(@hover)

            'Click the next point or enter a length. Enter or double-click to finish. Backspace removes a point. Esc cancels.'
          end

          def set_status(message, value)
            Sketchup.set_status_text(message, SB_PROMPT)
            Sketchup.set_status_text('Length', SB_VCB_LABEL)
            Sketchup.set_status_text(value, SB_VCB_VALUE)
          end

          def report_error(message)
            set_status(message, '')
            @on_error&.call(message)
          rescue StandardError => e
            warn("PathDrawTool error notification failed: #{e.message}")
          end

          def reset(view)
            @points.clear
            reset_inference(view)
          end

          def reset_inference(view)
            unlock(view)
            @hover = nil
            @ip_hover.clear
            @ip_anchor = @points.last && Sketchup::InputPoint.new(@points.last)
            view.tooltip = ''
          end

          def unlock(view)
            view.lock_inference
            @axis = nil
            @shift_locked = false
          end

          def toggle_axis(view, axis)
            return unless @ip_anchor

            was_locked = @axis == axis
            unlock(view)
            unless was_locked
              view.lock_inference(@ip_anchor, Sketchup::InputPoint.new(@points.last.offset(axis)))
              @axis = axis
            end
            @hover = hover_position
          end

          def lock_shift(view)
            return if @axis || !@ip_hover.valid?

            if @ip_anchor && !near?(@points.last, @ip_hover.position)
              view.lock_inference(@ip_anchor, @ip_hover)
            else
              view.lock_inference(@ip_hover)
            end
            @shift_locked = true
          end

          def pick(view, x, y)
            if @ip_anchor
              @ip_hover.pick(view, x, y, @ip_anchor)
            else
              @ip_hover.pick(view, x, y)
            end
            view.tooltip = @ip_hover.tooltip
            @hover = hover_position
            return unless @hover && @points.size >= 3
            return if near?(@points.last, @hover)

            if closing?(@hover) || (!@axis && !@shift_locked && cursor_near_start?(view, x, y))
              @hover = @points.first
              view.tooltip = 'Close path'
            end
          rescue StandardError
            @hover = nil
            @ip_hover.clear
            raise
          end

          def hover_position
            return unless @ip_hover.valid?

            point = @ip_hover.position
            @axis ? point.project_to_line([@points.last, @axis]) : point
          end

          def cursor_near_start?(view, x, y)
            start = view.screen_coords(@points.first)
            Math.hypot(start.x.to_f - x, start.y.to_f - y) <= SNAP_PIXELS
          end

          def near?(a, b)
            a.distance(b).to_f <= TOLERANCE_IN
          end

          def closing?(point)
            @points.size >= 3 && near?(@points.first, point)
          end

          def place(view, point)
            return if @points.last && near?(@points.last, point)
            return commit(view, closed: true) if closing?(point)

            if @points.any? { |previous| near?(previous, point) }
              raise ArgumentError, 'Pick a distinct path point.'
            end

            @points << point
            reset_inference(view)
          end

          def commit(view, closed:)
            reset_inference(view)
            path = Core::Geometry::PathData.new(
              points: @points.dup, closed: closed, segment_count: closed ? @points.size : @points.size - 1
            )
            result = if @mode == :profile
                       Core::Geometry::MiterSweep.build(view.model, path, @spec)
                     else
                       Core::AssemblyBuilder.build_from_path(view.model, path, @spec)
                     end
            @points.clear
            @ip_anchor = nil
            @on_complete&.call(result)
          end
        end
      end
    end
  end
end
