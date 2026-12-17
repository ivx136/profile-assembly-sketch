# frozen_string_literal: true

require 'json'

module DevName
  module ProfileAssembly
    Sketchup.require 'dev_profile_assembly/core/schema/profile_spec' unless defined?(Core::Schema::ProfileSpec)
    Sketchup.require 'dev_profile_assembly/core/schema/assembly_spec' unless defined?(Core::Schema::AssemblySpec)
    Sketchup.require 'dev_profile_assembly/core/schema/attribute_store' unless defined?(Core::Schema::AttributeStore)
    unless defined?(Core::Geometry::PathExtractor)
      Sketchup.require 'dev_profile_assembly/core/geometry/path_extractor'
    end
    Sketchup.require 'dev_profile_assembly/core/builder' unless defined?(Core::Builder)
    Sketchup.require 'dev_profile_assembly/core/assembly_builder' unless defined?(Core::AssemblyBuilder)

    module UI
      # Manages the single active HtmlDialog instance and JSON JS<->Ruby bridge.
      module DialogController
        PREFERENCES_KEY = 'DevName_ProfileAssembly_Dialog'
        ALLOWED_HANDLERS = %w[
          onInit
          onSelectionInfo
          onBuildResult
          onAssemblyPreset
          onAssemblyLoaded
        ].freeze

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
                message: 'No active SketchUp model.',
                selected_assembly: nil,
                available_definitions: []
              }
            end

            selected = selected_entities_for(model)
            selected_assembly = selected_assembly_summary(model, selected)
            definitions = available_definitions(model)
            edges = selected.grep(Sketchup::Edge).select(&:valid?)
            path_data = Core::Geometry::PathExtractor.extract(edges)
            kind = path_data.closed ? 'Closed loop' : 'Open path'
            {
              valid: true,
              edge_count: edges.size,
              closed: path_data.closed,
              segment_count: path_data.segment_count,
              message: "Ready (#{kind}, #{path_data.segment_count} segment(s)).",
              selected_assembly: selected_assembly,
              available_definitions: definitions
            }
          rescue Core::Geometry::PathError => e
            {
              valid: false,
              edge_count: edges ? edges.size : 0,
              closed: false,
              segment_count: 0,
              message: e.message,
              selected_assembly: selected_assembly,
              available_definitions: definitions || []
            }
          end

          private

          # Target runtime is SketchUp Desktop Ruby 3.2 (SketchUp 2024+);
          # HtmlDialog and set_on_closed are supported since SketchUp 2017.
          # rubocop:disable SketchupSuggestions/Compatibility
          def create_dialog
            ::UI::HtmlDialog.new(
              dialog_title: 'Profile Assembly Builder',
              preferences_key: PREFERENCES_KEY,
              scrollable: true,
              resizable: true,
              width: 480,
              height: 780,
              min_width: 380,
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
              with_build_lock(dialog) { handle_build_profile(raw_payload) }
            end

            dialog.add_action_callback('load_assembly_preset') do |_ctx, raw_preset, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_load_assembly_preset(raw_preset, raw_request_id)
            end

            dialog.add_action_callback('load_selected_assembly') do |_ctx, raw_request = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_load_selected_assembly(raw_request)
            end

            dialog.add_action_callback('build_assembly') do |_ctx, raw_payload|
              with_build_lock(dialog) { handle_build_assembly(raw_payload) }
            end

            dialog.add_action_callback('update_assembly') do |_ctx, raw_payload|
              with_build_lock(dialog) { handle_update_assembly(raw_payload) }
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

          def with_build_lock(dialog)
            return unless @dialog.equal?(dialog) && @ready
            return if @building

            @building = true
            begin
              yield
            ensure
              @building = false
            end
          end

          def initial_payload
            model = Sketchup.active_model
            {
              defaults: Core::Schema::ProfileSpec.new.to_h,
              presets: Core::Schema::ProfileSpec::VALID_PRESETS,
              anchors: Core::Schema::ProfileSpec::VALID_ANCHORS,
              selection: selection_summary(model),
              assembly_preset_names: Core::Schema::AssemblySpec::VALID_PRESETS,
              assembly_presets: build_assembly_presets_map,
              assembly_defaults: Core::Schema::AssemblySpec.preset('simple_railing').to_h,
              component_source_types: Core::Schema::ComponentMemberSpec::VALID_SOURCE_TYPES,
              spacing_modes: Core::Schema::ComponentMemberSpec::VALID_SPACING_MODES,
              span_types: Core::Schema::SpanMemberSpec::VALID_SPAN_TYPES,
              member_defaults: {
                profile: Core::Schema::ProfileMemberSpec.new.to_h,
                component: Core::Schema::ComponentMemberSpec.new.to_h,
                span: Core::Schema::SpanMemberSpec.new.to_h
              },
              available_definitions: available_definitions(model)
            }
          end

          def build_assembly_presets_map
            Core::Schema::AssemblySpec::VALID_PRESETS.each_with_object({}) do |preset_name, map|
              map[preset_name] = Core::Schema::AssemblySpec.preset(preset_name).to_h
            end
          end

          def selected_entities_for(model)
            return [] unless model.respond_to?(:selection) && model.selection.respond_to?(:to_a)

            model.selection.to_a
          end

          def selected_assembly_summary(model, selected_entities)
            assembly_groups = selected_entities.select do |entity|
              Core::Schema::AttributeStore.assembly_group?(entity)
            end
            return nil if assembly_groups.empty?

            if assembly_groups.size > 1
              return invalid_assembly_selection(
                count: assembly_groups.size,
                message: "Multiple assembly groups selected (#{assembly_groups.size}). " \
                         'Select exactly one assembly group.'
              )
            end

            group = assembly_groups.first
            group_name = group.name.to_s
            entity_id = entity_id_for(group)
            model_id = model_id_for(model)
            if selected_entities.size != 1
              return invalid_assembly_selection(
                count: 1,
                group_name: group_name,
                entity_id: entity_id,
                model_id: model_id,
                message: 'Select only one assembly group (deselect other entities) to load or update.'
              )
            end

            loaded = Core::Schema::AttributeStore.load_assembly(group)
            if loaded.nil?
              return invalid_assembly_selection(
                count: 1,
                group_name: group_name,
                entity_id: entity_id,
                model_id: model_id,
                message: 'Selected assembly group has invalid or corrupt metadata.'
              )
            end

            kind = loaded[:closed] ? 'Closed loop' : 'Open path'
            point_count = loaded[:path_points_mm].size
            {
              valid: true,
              count: 1,
              group_name: group_name,
              entity_id: entity_id,
              model_id: model_id,
              assembly: loaded[:assembly_spec].to_h,
              closed: loaded[:closed],
              path_point_count: point_count,
              message: "Assembly selected: #{group_name} (#{kind}, #{point_count} pt(s))."
            }
          end

          def invalid_assembly_selection(count:, message:, group_name: nil, entity_id: nil, model_id: nil)
            {
              valid: false,
              count: count,
              group_name: group_name,
              entity_id: entity_id,
              model_id: model_id,
              assembly: nil,
              closed: false,
              path_point_count: 0,
              message: message
            }
          end

          def resolve_selected_assembly!(model)
            raise ArgumentError, 'No active SketchUp model.' unless model.is_a?(Sketchup::Model)

            selected = selected_entities_for(model)
            assembly_groups = selected.select do |entity|
              Core::Schema::AttributeStore.assembly_group?(entity)
            end
            raise ArgumentError, 'Select one existing assembly group.' if assembly_groups.empty?

            if assembly_groups.size > 1
              raise ArgumentError,
                    "Multiple assembly groups selected (#{assembly_groups.size}). " \
                    'Select exactly one assembly group.'
            end
            if selected.size != 1
              raise ArgumentError, 'Select only one assembly group (deselect other entities) to load or update.'
            end

            group = assembly_groups.first
            loaded = Core::Schema::AttributeStore.load_assembly(group)
            raise ArgumentError, 'Selected assembly group has invalid or corrupt metadata.' if loaded.nil?

            [group, loaded]
          end

          def available_definitions(model)
            return [] unless model.is_a?(Sketchup::Model) && model.respond_to?(:definitions)

            definitions = model.definitions
            return [] unless definitions.respond_to?(:each)

            names = []
            definitions.each do |definition|
              next if definition.nil?
              next unless definition.respond_to?(:name)
              next if definition.respond_to?(:valid?) && !definition.valid?
              next if definition.respond_to?(:group?) && definition.group?
              next if definition.respond_to?(:image?) && definition.image?

              name = definition.name
              names << name if name.is_a?(String) && !name.empty?
            end
            names.uniq.sort
          end

          def entity_id_for(entity)
            entity.respond_to?(:entityID) ? entity.entityID : nil
          end

          def model_id_for(model)
            model.is_a?(Sketchup::Model) ? model.object_id : nil
          end

          def handle_build_profile(raw_payload)
            model = Sketchup.active_model
            payload = parse_payload(raw_payload)
            spec = Core::Schema::ProfileSpec.from_hash(payload).validate!
            result = Core::Builder.build_from_selection(model, spec)
            group = result[:group]
            kind = result[:closed] ? 'closed loop' : 'open path'

            dispatch(
              'onBuildResult',
              {
                ok: true,
                mode: 'profile',
                action: 'build',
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
                mode: 'profile',
                action: 'build',
                selection: selection_summary(model),
                message: e.message
              }
            )
          rescue StandardError => e
            dispatch(
              'onBuildResult',
              {
                ok: false,
                mode: 'profile',
                action: 'build',
                selection: selection_summary(model),
                message: "Unexpected build error: #{e.message}"
              }
            )
          end

          def handle_load_assembly_preset(raw_preset, raw_request_id = nil)
            preset_name, request_id = parse_preset_request(raw_preset, raw_request_id)
            unless preset_name.is_a?(String) || preset_name.is_a?(Symbol)
              raise ArgumentError, 'Assembly preset name must be a String.'
            end

            key = preset_name.to_s
            spec = Core::Schema::AssemblySpec.preset(key)
            dispatch(
              'onAssemblyPreset',
              {
                ok: true,
                preset_name: key,
                assembly: spec.to_h,
                request_id: request_id,
                message: "Loaded preset #{spec.assembly_name}."
              }
            )
          rescue Core::Schema::AssemblySpec::ValidationError, JSON::ParserError, ArgumentError => e
            safe_name = preset_name.is_a?(String) || preset_name.is_a?(Symbol) ? preset_name.to_s : ''
            dispatch(
              'onAssemblyPreset',
              {
                ok: false,
                preset_name: safe_name,
                assembly: nil,
                request_id: request_id,
                message: e.message
              }
            )
          end

          def handle_load_selected_assembly(raw_request = nil)
            model = Sketchup.active_model
            request_id = parse_request_id(raw_request)
            group, loaded = resolve_selected_assembly!(model)
            dispatch(
              'onAssemblyLoaded',
              {
                ok: true,
                group_name: group.name.to_s,
                entity_id: entity_id_for(group),
                model_id: model_id_for(model),
                assembly: loaded[:assembly_spec].to_h,
                closed: loaded[:closed],
                path_point_count: loaded[:path_points_mm].size,
                request_id: request_id,
                selection: selection_summary(model),
                message: "Loaded assembly from #{group.name}."
              }
            )
          rescue ArgumentError,
                 JSON::ParserError,
                 Core::Schema::AssemblySpec::ValidationError,
                 Core::Geometry::GeometryError => e
            dispatch(
              'onAssemblyLoaded',
              {
                ok: false,
                assembly: nil,
                request_id: request_id,
                selection: selection_summary(model),
                message: e.message
              }
            )
          rescue StandardError => e
            dispatch(
              'onAssemblyLoaded',
              {
                ok: false,
                assembly: nil,
                request_id: request_id,
                selection: selection_summary(model),
                message: "Unexpected error loading assembly: #{e.message}"
              }
            )
          end

          def handle_build_assembly(raw_payload)
            model = Sketchup.active_model
            spec = parse_assembly_spec(raw_payload)
            result = Core::AssemblyBuilder.build_from_selection(model, spec)
            dispatch_assembly_build_result(model, result, action: 'build', verb: 'Built')
          rescue Core::Schema::AssemblySpec::ValidationError,
                 Core::Schema::ProfileSpec::ValidationError,
                 Core::Geometry::PathError,
                 Core::Geometry::GeometryError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch_assembly_build_error(model, action: 'build', message: e.message)
          rescue StandardError => e
            dispatch_assembly_build_error(
              model,
              action: 'build',
              message: "Unexpected assembly build error: #{e.message}"
            )
          end

          def handle_update_assembly(raw_payload)
            model = Sketchup.active_model
            group, _loaded = resolve_selected_assembly!(model)
            target_entity_id, target_model_id, raw_assembly = parse_update_envelope(raw_payload)
            validate_update_target!(model, group, target_entity_id, target_model_id)
            spec = parse_assembly_spec(raw_assembly)
            result = Core::AssemblyBuilder.rebuild_group(model, group, spec)
            dispatch_assembly_build_result(model, result, action: 'update', verb: 'Updated')
          rescue Core::Schema::AssemblySpec::ValidationError,
                 Core::Schema::ProfileSpec::ValidationError,
                 Core::Geometry::PathError,
                 Core::Geometry::GeometryError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch_assembly_build_error(model, action: 'update', message: e.message)
          rescue StandardError => e
            dispatch_assembly_build_error(
              model,
              action: 'update',
              message: "Unexpected assembly update error: #{e.message}"
            )
          end

          def dispatch_assembly_build_result(model, result, action:, verb:)
            group = result[:group]
            kind = result[:closed] ? 'closed loop' : 'open path'
            profile_count = result[:profile_count].to_i
            component_count = result[:component_count].to_i
            span_count = result[:span_count].to_i
            face_count = result[:face_count].to_i

            dispatch(
              'onBuildResult',
              {
                ok: true,
                mode: 'assembly',
                action: action,
                group_name: group.name,
                entity_id: entity_id_for(group),
                model_id: model_id_for(model),
                profile_count: profile_count,
                component_count: component_count,
                span_count: span_count,
                member_counts: {
                  profiles: profile_count,
                  components: component_count,
                  spans: span_count
                },
                face_count: face_count,
                closed: result[:closed],
                schema_version: result[:schema_version],
                selection: selection_summary(model),
                message: "#{verb} #{group.name} (#{kind}, #{profile_count} profile(s), " \
                         "#{component_count} component(s), #{span_count} span(s), #{face_count} faces)."
              }
            )
          end

          def dispatch_assembly_build_error(model, action:, message:)
            dispatch(
              'onBuildResult',
              {
                ok: false,
                mode: 'assembly',
                action: action,
                selection: selection_summary(model),
                message: message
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

          def parse_assembly_spec(raw_payload)
            spec =
              case raw_payload
              when Hash
                Core::Schema::AssemblySpec.from_hash(raw_payload)
              when String
                Core::Schema::AssemblySpec.from_json(raw_payload)
              else
                raise ArgumentError, 'Assembly payload must be a JSON object.'
              end
            spec.validate!
          end

          def parse_update_envelope(raw_payload)
            raw_hash = parse_json_hash(raw_payload, 'Assembly update payload must be a JSON object.')
            envelope = Core::Schema::AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Assembly update')
            Core::Schema::AssemblySpec::Coercion.reject_unknown_keys!(
              envelope,
              %i[target_entity_id target_model_id assembly],
              'assembly update'
            )

            target_entity_id = envelope[:target_entity_id]
            unless target_entity_id.is_a?(Integer)
              raise ArgumentError,
                    'Update target_entity_id is required. Click "Load Selected Assembly" before updating.'
            end

            target_model_id = envelope[:target_model_id]
            unless target_model_id.is_a?(Integer)
              raise ArgumentError,
                    'Update target_model_id is required. Click "Load Selected Assembly" before updating.'
            end
            raise ArgumentError, 'Assembly update payload is missing assembly.' unless envelope.key?(:assembly)

            [target_entity_id, target_model_id, envelope[:assembly]]
          end

          def validate_update_target!(model, group, target_entity_id, target_model_id)
            current_model_id = model_id_for(model)
            unless current_model_id.is_a?(Integer) && target_model_id.is_a?(Integer) &&
                   current_model_id == target_model_id
              raise ArgumentError,
                    'Active SketchUp model changed since the assembly was loaded. ' \
                    'Click "Load Selected Assembly" before updating.'
            end

            current_id = entity_id_for(group)
            return if current_id.is_a?(Integer) && target_entity_id.is_a?(Integer) &&
                      current_id == target_entity_id

            raise ArgumentError,
                  "Selected assembly changed (expected target ID #{target_entity_id}, " \
                  "found #{current_id.inspect}). Click \"Load Selected Assembly\" before updating."
          end

          def parse_preset_request(raw_preset, raw_request_id)
            request_id = validate_optional_request_id(raw_request_id)
            if raw_preset.is_a?(Hash) || (raw_preset.is_a?(String) && raw_preset.lstrip.start_with?('{'))
              raw_hash = parse_json_hash(raw_preset, 'Assembly preset payload must be a JSON object.')
              envelope = Core::Schema::AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Assembly preset')
              Core::Schema::AssemblySpec::Coercion.reject_unknown_keys!(
                envelope,
                %i[preset_name request_id],
                'assembly preset'
              )
              if envelope.key?(:request_id)
                request_id = validate_optional_request_id(envelope[:request_id])
              end
              return [envelope[:preset_name], request_id]
            end

            [raw_preset, request_id]
          end

          def parse_request_id(raw_request)
            return nil if raw_request.nil?
            return raw_request if raw_request.is_a?(Integer)
            return nil if raw_request.is_a?(String) && raw_request.strip.empty?

            raw_hash = parse_json_hash(raw_request, 'Request payload must be a JSON object or integer.')
            envelope = Core::Schema::AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Assembly request')
            Core::Schema::AssemblySpec::Coercion.reject_unknown_keys!(
              envelope,
              %i[request_id],
              'assembly request'
            )
            validate_optional_request_id(envelope[:request_id])
          end

          def validate_optional_request_id(value)
            return nil if value.nil?
            return value if value.is_a?(Integer)

            raise ArgumentError, 'request_id must be an Integer.'
          end

          def parse_json_hash(raw_payload, error_message)
            parsed =
              case raw_payload
              when Hash
                raw_payload
              when String
                JSON.parse(Core::Schema::AssemblySpec::Coercion.json_text(raw_payload, 'JSON payload'))
              else
                raise ArgumentError, error_message
              end
            raise ArgumentError, error_message unless parsed.is_a?(Hash)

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
