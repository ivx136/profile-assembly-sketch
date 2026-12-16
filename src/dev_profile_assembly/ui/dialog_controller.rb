# frozen_string_literal: true

require 'json'

module DevName
  module ProfileAssembly
    module UI
      # Manages the single active HtmlDialog instance and JSON JS<->Ruby bridge.
      module DialogController
        PREFERENCES_KEY = 'DevName_ProfileAssembly_Dialog'
        ALLOWED_HANDLERS = %w[onInit onSelectionInfo onBuildResult].freeze

        @dialog = nil
        @ready = false
        @building = false

        class << self
          def show
            if @dialog&.visible?
              @dialog.bring_to_front
              return @dialog
            end

            dialog = create_dialog
            @dialog = dialog
            @ready = false
            @building = false
            register_callbacks(dialog)
            dialog.set_file(dialog_html_path)
            dialog.show
            dialog
          end

          def close
            return unless @dialog

            dialog = @dialog
            @dialog = nil
            @ready = false
            @building = false
            dialog.close if dialog.visible?
          end

          def visible?
            !@dialog.nil? && @dialog.visible?
          end

          def dispatch(handler_name, payload)
            unless ALLOWED_HANDLERS.include?(handler_name)
              raise ArgumentError, "Unsupported UI handler: #{handler_name}"
            end
            return false unless @dialog&.visible? && @ready

            @dialog.execute_script("window.ProfileAssemblyUI.#{handler_name}(#{JSON.generate(payload)})")
            true
          end

          def selection_summary(model)
            unless model.is_a?(Sketchup::Model)
              return {
                valid: false,
                edge_count: 0,
                closed: false,
                segment_count: 0,
                message: 'No active SketchUp model.'
              }
            end

            edges = model.selection.grep(Sketchup::Edge).select(&:valid?)
            path_data = Core::Geometry::PathExtractor.extract(edges)
            kind = path_data.closed ? 'Closed loop' : 'Open path'
            {
              valid: true,
              edge_count: edges.size,
              closed: path_data.closed,
              segment_count: path_data.segment_count,
              message: "Ready (#{kind}, #{path_data.segment_count} segment(s))."
            }
          rescue Core::Geometry::PathError => e
            {
              valid: false,
              edge_count: edges ? edges.size : 0,
              closed: false,
              segment_count: 0,
              message: e.message
            }
          end

          private

          # Target runtime is SketchUp Desktop Ruby 3.2 (SketchUp 2024+);
          # HtmlDialog and set_on_closed are supported since SketchUp 2017.
          # rubocop:disable SketchupSuggestions/Compatibility
          def create_dialog
            ::UI::HtmlDialog.new(
              dialog_title: 'Profile Assembly — Single Profile Builder',
              preferences_key: PREFERENCES_KEY,
              scrollable: true,
              resizable: true,
              width: 420,
              height: 720,
              min_width: 360,
              min_height: 540,
              style: ::UI::HtmlDialog::STYLE_DIALOG
            )
          end

          def register_callbacks(dialog)
            dialog.add_action_callback('ready') do |_ctx|
              next unless @dialog.equal?(dialog)

              @ready = true
              dispatch('onInit', initial_payload)
            end

            dialog.add_action_callback('get_selection_info') do |_ctx|
              next unless @dialog.equal?(dialog) && @ready

              dispatch('onSelectionInfo', selection_summary(Sketchup.active_model))
            end

            dialog.add_action_callback('build_profile') do |_ctx, raw_payload|
              next unless @dialog.equal?(dialog) && @ready
              next if @building

              @building = true
              begin
                handle_build_profile(raw_payload)
              ensure
                @building = false
              end
            end

            dialog.set_on_closed do
              if @dialog.equal?(dialog)
                @dialog = nil
                @ready = false
                @building = false
              end
            end
          end
          # rubocop:enable SketchupSuggestions/Compatibility

          def initial_payload
            {
              defaults: Core::Schema::ProfileSpec.new.to_h,
              presets: Core::Schema::ProfileSpec::VALID_PRESETS,
              anchors: Core::Schema::ProfileSpec::VALID_ANCHORS,
              selection: selection_summary(Sketchup.active_model)
            }
          end

          def handle_build_profile(raw_payload)
            model = Sketchup.active_model
            payload = parse_payload(raw_payload)
            spec = Core::Schema::ProfileSpec.from_hash(payload)
            result = Core::Builder.build_from_selection(model, spec)
            group = result[:group]
            kind = result[:closed] ? 'closed loop' : 'open path'

            dispatch(
              'onBuildResult',
              {
                ok: true,
                group_name: group.name,
                face_count: result[:face_count],
                edge_count: result[:edge_count],
                closed: result[:closed],
                selection: selection_summary(model),
                message: "Built #{group.name} (#{kind}, #{result[:face_count]} faces)."
              }
            )
          rescue Core::Schema::ProfileSpec::ValidationError,
                 Core::Geometry::PathError,
                 Core::Geometry::GeometryError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch(
              'onBuildResult',
              {
                ok: false,
                selection: selection_summary(model),
                message: e.message
              }
            )
          rescue StandardError => e
            dispatch(
              'onBuildResult',
              {
                ok: false,
                selection: selection_summary(model),
                message: "Unexpected build error: #{e.message}"
              }
            )
          end

          def parse_payload(raw_payload)
            parsed =
              case raw_payload
              when Hash
                raw_payload
              when String
                JSON.parse(raw_payload)
              else
                raise ArgumentError, 'Profile payload must be a JSON object.'
              end
            raise ArgumentError, 'Profile payload must be a JSON object.' unless parsed.is_a?(Hash)

            parsed
          end

          def dialog_html_path
            base_dir = __dir__.dup
            if base_dir.encoding == Encoding::ASCII_8BIT
              utf8 = base_dir.dup.force_encoding(Encoding::UTF_8)
              base_dir = utf8 if utf8.valid_encoding?
            elsif base_dir.encoding != Encoding::UTF_8 && base_dir.valid_encoding?
              base_dir = base_dir.encode(Encoding::UTF_8)
            end
            File.join(base_dir, 'dialog.html')
          end
        end
      end
    end
  end
end
