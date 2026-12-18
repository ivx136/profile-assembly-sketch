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
    unless defined?(Core::Geometry::FaceProfileExtractor)
      Sketchup.require 'dev_profile_assembly/core/geometry/face_profile_extractor'
    end
    unless defined?(Core::Library::PresetStore)
      Sketchup.require 'dev_profile_assembly/core/library/preset_store'
    end
    Sketchup.require 'dev_profile_assembly/core/builder' unless defined?(Core::Builder)
    Sketchup.require 'dev_profile_assembly/core/assembly_builder' unless defined?(Core::AssemblyBuilder)
    unless defined?(DevName::ProfileAssembly::UI::Tools::PathDrawTool)
      Sketchup.require 'dev_profile_assembly/ui/tools/path_draw_tool'
    end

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
          onFaceProfilePicked
          onToolStatus
          onUserPresets
          onUserPresetLoaded
          onLibraryActionResult
        ].freeze

        @dialog = nil
        @ready = false
        @building = false
        @preset_store = nil

        class << self
          attr_writer :preset_store

          def preset_store
            @preset_store ||= Core::Library::PresetStore.new
          end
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

            dialog.add_action_callback('load_selected_assembly') do |_ctx, raw_request = nil, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_load_selected_assembly(raw_request, raw_request_id)
            end

            dialog.add_action_callback('build_assembly') do |_ctx, raw_payload|
              with_build_lock(dialog) { handle_build_assembly(raw_payload) }
            end

            dialog.add_action_callback('update_assembly') do |_ctx, raw_payload|
              with_build_lock(dialog) { handle_update_assembly(raw_payload) }
            end

            dialog.add_action_callback('start_draw_path') do |_ctx, raw_payload, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              if @building
                dispatch_tool_start_error(
                  'profile',
                  safe_bridge_request_id(raw_payload, raw_request_id),
                  'Another build operation is currently in progress.'
                )
                next
              end

              handle_start_draw_path(dialog, raw_payload, raw_request_id)
            end

            dialog.add_action_callback('pick_face_profile') do |_ctx, raw_payload = nil, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_pick_face_profile(raw_payload, raw_request_id)
            end

            dialog.add_action_callback('list_user_presets') do |_ctx, raw_payload = nil, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_list_user_presets(raw_payload, raw_request_id)
            end

            dialog.add_action_callback('save_user_preset') do |_ctx, raw_payload, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_save_user_preset(raw_payload, raw_request_id)
            end

            dialog.add_action_callback('load_user_preset') do |_ctx, raw_payload, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_load_user_preset(raw_payload, raw_request_id)
            end

            dialog.add_action_callback('delete_user_preset') do |_ctx, raw_payload, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_delete_user_preset(raw_payload, raw_request_id)
            end

            dialog.add_action_callback('export_user_presets') do |_ctx, raw_payload = nil, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_export_user_presets(raw_payload, raw_request_id)
            end

            dialog.add_action_callback('import_user_presets') do |_ctx, raw_payload = nil, raw_request_id = nil|
              next unless @dialog.equal?(dialog) && @ready

              handle_import_user_presets(raw_payload, raw_request_id)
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
              available_definitions: available_definitions(model),
              user_presets: safe_user_presets_payload,
              preset_conflict_modes: Core::Library::PresetStore::CONFLICT_MODES
            }
          end

          def safe_user_presets_payload
            store = preset_store
            {
              profile: safe_list_presets(store, 'profile'),
              assembly: safe_list_presets(store, 'assembly')
            }
          rescue StandardError
            { profile: [], assembly: [] }
          end

          def safe_list_presets(store, kind)
            store.list(kind)
          rescue Core::Library::LibraryError, StandardError
            []
          end

          def current_user_presets_payload
            store = preset_store
            {
              profile: store.list('profile'),
              assembly: store.list('assembly')
            }
          end

          def refresh_user_presets_with_warning
            store = preset_store
            warnings = []
            presets = {}
            Core::Library::PresetStore::VALID_KINDS.each do |kind_name|
              presets[kind_name.to_sym] = store.list(kind_name)
            rescue Core::Library::LibraryError, StandardError => e
              presets[kind_name.to_sym] = nil
              warnings << "Could not refresh #{kind_name} presets: #{e.message}"
            end
            [presets, warnings.empty? ? nil : warnings.join(' ')]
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
            dispatch_profile_build_result(model, result, action: 'build')
          rescue Core::Schema::ProfileSpec::ValidationError,
                 Core::Geometry::PathError,
                 Core::Geometry::GeometryError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch_profile_build_error(model, action: 'build', message: e.message)
          rescue StandardError => e
            dispatch_profile_build_error(
              model,
              action: 'build',
              message: "Unexpected build error: #{e.message}"
            )
          end

          def dispatch_profile_build_result(model, result, action:, tool_request_id: nil)
            group = result[:group]
            group_name = group.respond_to?(:name) ? group.name.to_s : ''
            kind = result[:closed] ? 'closed loop' : 'open path'
            payload = {
              ok: true,
              mode: 'profile',
              action: action,
              group_name: group_name,
              face_count: result[:face_count],
              edge_count: result[:edge_count],
              closed: result[:closed],
              selection: selection_summary(model),
              message: "Built #{group_name} (#{kind}, #{result[:face_count]} faces)."
            }
            if action == 'draw_path'
              payload[:source] = 'draw_path'
              payload[:tool_request_id] = tool_request_id
            end

            dispatch('onBuildResult', payload)
          end

          def dispatch_profile_build_error(model, action:, message:)
            dispatch(
              'onBuildResult',
              {
                ok: false,
                mode: 'profile',
                action: action,
                selection: selection_summary(model),
                message: message
              }
            )
          end

          def handle_load_assembly_preset(raw_preset, raw_request_id = nil)
            request_id = nil
            request_id = validate_optional_request_id(raw_request_id)
            preset_name, request_id = parse_preset_request(raw_preset, request_id)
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

          def handle_load_selected_assembly(raw_request = nil, raw_request_id = nil)
            model = Sketchup.active_model
            request_id = nil
            request_id = validate_optional_request_id(raw_request_id)
            request_id = merge_request_ids!(request_id, parse_request_id(raw_request))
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

          def dispatch_assembly_build_result(model, result, action:, verb:, tool_request_id: nil)
            group = result[:group]
            kind = result[:closed] ? 'closed loop' : 'open path'
            profile_count = result[:profile_count].to_i
            component_count = result[:component_count].to_i
            span_count = result[:span_count].to_i
            face_count = result[:face_count].to_i
            payload = {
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
            if action == 'draw_path'
              payload[:source] = 'draw_path'
              payload[:tool_request_id] = tool_request_id
            end

            dispatch('onBuildResult', payload)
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

          def handle_start_draw_path(dialog, raw_payload, raw_request_id = nil)
            request_id = nil
            mode_str = nil
            request_id = validate_optional_request_id(raw_request_id)
            envelope = parse_required_envelope(
              raw_payload,
              allowed_keys: %i[mode spec request_id],
              label: 'Draw path',
              error_message: 'Draw path payload must be a JSON object.'
            )
            payload_req_id = validate_optional_request_id(envelope[:request_id])
            request_id = merge_request_ids!(request_id, payload_req_id)
            mode_str = normalize_draw_mode!(envelope[:mode])
            raise ArgumentError, 'Draw path spec is required.' unless envelope.key?(:spec)

            spec = if mode_str == 'assembly'
                     parse_assembly_spec(envelope[:spec])
                   else
                     Core::Schema::ProfileSpec.from_hash(parse_payload(envelope[:spec])).validate!
                   end

            model = Sketchup.active_model
            unless model.is_a?(Sketchup::Model) && model.respond_to?(:select_tool)
              raise ArgumentError, 'No active SketchUp model.'
            end

            tool = UI::Tools::PathDrawTool.new(
              mode: mode_str.to_sym,
              spec: spec,
              on_complete: ->(result) { handle_draw_path_complete(dialog, mode_str, request_id, result) },
              on_cancel: ->(reason) { handle_draw_path_cancel(dialog, mode_str, request_id, reason) },
              on_error: ->(err_msg) { handle_draw_path_error(dialog, mode_str, request_id, err_msg) }
            )
            model.select_tool(tool)
            dispatch(
              'onToolStatus',
              {
                ok: true,
                active: true,
                status: 'active',
                mode: mode_str,
                request_id: request_id,
                message: "Draw Path Tool active (#{mode_str}). Click points in viewport; " \
                         'Enter or double-click to finish, click start point to close, Esc to cancel.'
              }
            )
          rescue Core::Schema::ProfileSpec::ValidationError,
                 Core::Schema::AssemblySpec::ValidationError,
                 Core::Geometry::GeometryError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch_tool_start_error(mode_str, request_id, e.message)
          rescue StandardError => e
            dispatch_tool_start_error(mode_str, request_id, "Unexpected draw tool error: #{e.message}")
          end

          def handle_draw_path_complete(dialog, mode_str, request_id, result)
            return unless @dialog.equal?(dialog) && @ready

            current_model = Sketchup.active_model
            group = result.is_a?(Hash) ? result[:group] : nil
            group_name = group.respond_to?(:name) ? group.name.to_s : ''
            dispatch(
              'onToolStatus',
              {
                ok: true,
                active: true,
                status: 'completed',
                mode: mode_str,
                request_id: request_id,
                group_name: group_name,
                message: "Draw Path Tool finished (#{group_name.empty? ? mode_str : group_name})."
              }
            )
            if mode_str == 'assembly'
              dispatch_assembly_build_result(
                current_model,
                result,
                action: 'draw_path',
                verb: 'Built',
                tool_request_id: request_id
              )
            else
              dispatch_profile_build_result(
                current_model,
                result,
                action: 'draw_path',
                tool_request_id: request_id
              )
            end
          end

          def handle_draw_path_cancel(dialog, mode_str, request_id, reason)
            return unless @dialog.equal?(dialog) && @ready

            dispatch(
              'onToolStatus',
              {
                ok: true,
                active: false,
                status: 'cancelled',
                reason: reason.to_s,
                mode: mode_str,
                request_id: request_id,
                message: "Draw Path Tool cancelled (#{reason})."
              }
            )
          end

          def handle_draw_path_error(dialog, mode_str, request_id, err_msg)
            return unless @dialog.equal?(dialog) && @ready

            current_model = Sketchup.active_model
            message = err_msg.to_s
            dispatch(
              'onToolStatus',
              {
                ok: false,
                active: true,
                status: 'error',
                mode: mode_str,
                request_id: request_id,
                message: message
              }
            )
            dispatch(
              'onBuildResult',
              {
                ok: false,
                mode: mode_str,
                action: 'draw_path',
                source: 'draw_path',
                tool_request_id: request_id,
                selection: selection_summary(current_model),
                message: message
              }
            )
          end

          def dispatch_tool_start_error(mode_str, request_id, message)
            dispatch(
              'onToolStatus',
              {
                ok: false,
                active: false,
                status: 'error',
                mode: mode_str || 'profile',
                request_id: request_id,
                message: message
              }
            )
          end

          def handle_pick_face_profile(raw_payload = nil, raw_request_id = nil)
            request_id = nil
            request_id = validate_optional_request_id(raw_request_id)
            request_id = merge_request_ids!(request_id, parse_request_id(raw_payload))
            model = Sketchup.active_model
            unless model.is_a?(Sketchup::Model) && model.respond_to?(:selection)
              raise ArgumentError, 'No active SketchUp model.'
            end

            extracted = Core::Geometry::FaceProfileExtractor.extract_from_selection(model.selection)
            vertex_count = extracted[:vertex_count].to_i
            dispatch(
              'onFaceProfilePicked',
              {
                ok: true,
                request_id: request_id,
                points_mm: extracted[:points_mm],
                width_mm: extracted[:width_mm],
                height_mm: extracted[:height_mm],
                vertex_count: vertex_count,
                message: "Picked face profile (#{extracted[:width_mm]} x #{extracted[:height_mm]} mm, " \
                         "#{vertex_count} vertices)."
              }
            )
          rescue Core::Geometry::FaceExtractionError,
                 Core::Geometry::GeometryError,
                 Core::Schema::AssemblySpec::ValidationError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch(
              'onFaceProfilePicked',
              {
                ok: false,
                request_id: request_id,
                message: e.message
              }
            )
          rescue StandardError => e
            dispatch(
              'onFaceProfilePicked',
              {
                ok: false,
                request_id: request_id,
                message: "Unexpected face extraction error: #{e.message}"
              }
            )
          end

          def handle_list_user_presets(raw_payload = nil, raw_request_id = nil)
            request_id = nil
            kind = nil
            request_id = validate_optional_request_id(raw_request_id)
            envelope = parse_optional_envelope(
              raw_payload,
              allowed_keys: %i[kind request_id],
              label: 'List presets',
              error_message: 'List presets payload must be a JSON object.'
            )
            payload_req_id = validate_optional_request_id(envelope[:request_id])
            request_id = merge_request_ids!(request_id, payload_req_id)
            if envelope.key?(:kind) && !envelope[:kind].nil? && envelope[:kind].to_s != ''
              kind = normalize_preset_kind!(envelope[:kind])
            end

            presets = current_user_presets_payload
            dispatch(
              'onUserPresets',
              {
                ok: true,
                action: 'list',
                kind: kind,
                request_id: request_id,
                presets: presets,
                message: 'User presets refreshed.'
              }
            )
          rescue Core::Library::LibraryError,
                 Core::Schema::AssemblySpec::ValidationError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch_user_presets_error(action: 'list', kind: kind, request_id: request_id, message: e.message)
          rescue StandardError => e
            dispatch_user_presets_error(
              action: 'list',
              kind: kind,
              request_id: request_id,
              message: "Unexpected error listing presets: #{e.message}"
            )
          end

          def handle_save_user_preset(raw_payload, raw_request_id = nil)
            request_id = nil
            kind = nil
            request_id = validate_optional_request_id(raw_request_id)
            envelope = parse_required_envelope(
              raw_payload,
              allowed_keys: %i[kind name spec request_id],
              label: 'Save preset',
              error_message: 'Save preset payload must be a JSON object.'
            )
            payload_req_id = validate_optional_request_id(envelope[:request_id])
            request_id = merge_request_ids!(request_id, payload_req_id)
            kind = normalize_preset_kind!(envelope[:kind])
            raise ArgumentError, 'Preset name is required.' unless envelope.key?(:name)
            raise ArgumentError, 'Preset spec is required.' unless envelope.key?(:spec)

            spec_hash = parse_preset_spec_hash(envelope[:spec])
            saved = preset_store.save(kind, envelope[:name], spec_hash)
            presets, refresh_warning = refresh_user_presets_with_warning
            msg = "Saved #{kind} preset \"#{saved[:name]}\"."
            msg = "#{msg} (#{refresh_warning})" if refresh_warning
            dispatch(
              'onUserPresets',
              {
                ok: true,
                action: 'save',
                kind: kind,
                request_id: request_id,
                saved: {
                  id: saved[:id],
                  name: saved[:name],
                  kind: saved[:kind],
                  updated_at: saved[:updated_at]
                },
                presets: presets,
                refresh_warning: refresh_warning,
                message: msg
              }
            )
          rescue Core::Library::LibraryError,
                 Core::Schema::ProfileSpec::ValidationError,
                 Core::Schema::AssemblySpec::ValidationError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch_user_presets_error(action: 'save', kind: kind, request_id: request_id, message: e.message)
          rescue StandardError => e
            dispatch_user_presets_error(
              action: 'save',
              kind: kind,
              request_id: request_id,
              message: "Unexpected error saving preset: #{e.message}"
            )
          end

          def handle_load_user_preset(raw_payload, raw_request_id = nil)
            request_id = nil
            kind = nil
            identifier = nil
            request_id = validate_optional_request_id(raw_request_id)
            envelope = parse_required_envelope(
              raw_payload,
              allowed_keys: %i[kind identifier request_id],
              label: 'Load preset',
              error_message: 'Load preset payload must be a JSON object.'
            )
            payload_req_id = validate_optional_request_id(envelope[:request_id])
            request_id = merge_request_ids!(request_id, payload_req_id)
            kind = normalize_preset_kind!(envelope[:kind])
            identifier = require_preset_identifier!(envelope[:identifier])
            record = preset_store.get(kind, identifier)
            if record.nil?
              dispatch(
                'onUserPresetLoaded',
                {
                  ok: false,
                  kind: kind,
                  identifier: identifier,
                  request_id: request_id,
                  preset: nil,
                  spec: nil,
                  message: "Preset \"#{identifier}\" was not found."
                }
              )
              return
            end

            dispatch(
              'onUserPresetLoaded',
              {
                ok: true,
                kind: kind,
                identifier: identifier,
                request_id: request_id,
                preset: {
                  id: record[:id],
                  name: record[:name],
                  kind: record[:kind],
                  updated_at: record[:updated_at]
                },
                spec: record[:spec_hash],
                message: "Loaded #{kind} preset \"#{record[:name]}\"."
              }
            )
          rescue Core::Library::LibraryError,
                 Core::Schema::AssemblySpec::ValidationError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch_user_preset_load_error(kind: kind, identifier: identifier, request_id: request_id, message: e.message)
          rescue StandardError => e
            dispatch_user_preset_load_error(
              kind: kind,
              identifier: identifier,
              request_id: request_id,
              message: "Unexpected error loading preset: #{e.message}"
            )
          end

          def handle_delete_user_preset(raw_payload, raw_request_id = nil)
            request_id = nil
            kind = nil
            identifier = nil
            request_id = validate_optional_request_id(raw_request_id)
            envelope = parse_required_envelope(
              raw_payload,
              allowed_keys: %i[kind identifier request_id],
              label: 'Delete preset',
              error_message: 'Delete preset payload must be a JSON object.'
            )
            payload_req_id = validate_optional_request_id(envelope[:request_id])
            request_id = merge_request_ids!(request_id, payload_req_id)
            kind = normalize_preset_kind!(envelope[:kind])
            identifier = require_preset_identifier!(envelope[:identifier])
            deleted = preset_store.delete(kind, identifier)
            unless deleted
              dispatch(
                'onUserPresets',
                {
                  ok: false,
                  action: 'delete',
                  kind: kind,
                  identifier: identifier,
                  deleted: false,
                  request_id: request_id,
                  presets: safe_user_presets_payload,
                  message: "Preset \"#{identifier}\" was not found."
                }
              )
              return
            end

            presets, refresh_warning = refresh_user_presets_with_warning
            msg = "Deleted #{kind} preset."
            msg = "#{msg} (#{refresh_warning})" if refresh_warning
            dispatch(
              'onUserPresets',
              {
                ok: true,
                action: 'delete',
                kind: kind,
                identifier: identifier,
                deleted: true,
                request_id: request_id,
                presets: presets,
                refresh_warning: refresh_warning,
                message: msg
              }
            )
          rescue Core::Library::LibraryError,
                 Core::Schema::AssemblySpec::ValidationError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch(
              'onUserPresets',
              {
                ok: false,
                action: 'delete',
                kind: kind,
                identifier: identifier,
                deleted: false,
                request_id: request_id,
                presets: safe_user_presets_payload,
                message: e.message
              }
            )
          rescue StandardError => e
            dispatch(
              'onUserPresets',
              {
                ok: false,
                action: 'delete',
                kind: kind,
                identifier: identifier,
                deleted: false,
                request_id: request_id,
                presets: safe_user_presets_payload,
                message: "Unexpected error deleting preset: #{e.message}"
              }
            )
          end

          def handle_export_user_presets(raw_payload = nil, raw_request_id = nil)
            request_id = nil
            request_id = validate_optional_request_id(raw_request_id)
            envelope = parse_optional_envelope(
              raw_payload,
              allowed_keys: %i[request_id kinds],
              label: 'Export presets',
              error_message: 'Export payload must be a JSON object.'
            )
            payload_req_id = validate_optional_request_id(envelope[:request_id])
            request_id = merge_request_ids!(request_id, payload_req_id)
            kinds = normalize_export_kinds!(envelope[:kinds])
            path = ::UI.savepanel('Export Profile Assembly Presets', '', 'profile_assembly_presets.json')
            if path.nil? || !path.is_a?(String) || path.strip.empty?
              dispatch(
                'onLibraryActionResult',
                {
                  ok: true,
                  action: 'export',
                  cancelled: true,
                  request_id: request_id,
                  message: 'Export cancelled.'
                }
              )
              return
            end

            bundle = preset_store.export_bundle(path, kinds: kinds)
            profile_count = bundle['profiles'].size
            assembly_count = bundle['assemblies'].size
            dispatch(
              'onLibraryActionResult',
              {
                ok: true,
                action: 'export',
                cancelled: false,
                request_id: request_id,
                path: path,
                profile_count: profile_count,
                assembly_count: assembly_count,
                message: "Exported #{profile_count} profile(s) and #{assembly_count} assembly preset(s)."
              }
            )
          rescue Core::Library::LibraryError,
                 Core::Schema::AssemblySpec::ValidationError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch(
              'onLibraryActionResult',
              {
                ok: false,
                action: 'export',
                cancelled: false,
                request_id: request_id,
                message: e.message
              }
            )
          rescue StandardError => e
            dispatch(
              'onLibraryActionResult',
              {
                ok: false,
                action: 'export',
                cancelled: false,
                request_id: request_id,
                message: "Unexpected export error: #{e.message}"
              }
            )
          end

          def handle_import_user_presets(raw_payload = nil, raw_request_id = nil)
            request_id = nil
            on_conflict = 'skip'
            request_id = validate_optional_request_id(raw_request_id)
            envelope = parse_optional_envelope(
              raw_payload,
              allowed_keys: %i[on_conflict request_id],
              label: 'Import presets',
              error_message: 'Import payload must be a JSON object.'
            )
            payload_req_id = validate_optional_request_id(envelope[:request_id])
            request_id = merge_request_ids!(request_id, payload_req_id)
            on_conflict = normalize_conflict_mode!(envelope[:on_conflict])
            path = ::UI.openpanel('Import Profile Assembly Presets', '', 'JSON Files|*.json||')
            if path.nil? || !path.is_a?(String) || path.strip.empty?
              dispatch(
                'onLibraryActionResult',
                {
                  ok: true,
                  action: 'import',
                  cancelled: true,
                  on_conflict: on_conflict,
                  request_id: request_id,
                  message: 'Import cancelled.'
                }
              )
              return
            end

            summary = preset_store.import_bundle(path, on_conflict: on_conflict)
            refreshed, refresh_warning = refresh_user_presets_with_warning
            err_count = summary[:errors].size
            base_msg = "Imported #{summary[:imported]}, overwritten #{summary[:overwritten]}, " \
                       "renamed #{summary[:renamed]}, skipped #{summary[:skipped]}."
            msg = err_count.positive? ? "#{base_msg} (#{err_count} entry error(s).)" : base_msg
            msg = "#{msg} (#{refresh_warning})" if refresh_warning

            dispatch(
              'onLibraryActionResult',
              {
                ok: true,
                action: 'import',
                cancelled: false,
                on_conflict: on_conflict,
                request_id: request_id,
                path: path,
                summary: summary,
                presets: refreshed,
                refresh_warning: refresh_warning,
                message: msg
              }
            )
          rescue Core::Library::LibraryError,
                 Core::Schema::AssemblySpec::ValidationError,
                 JSON::ParserError,
                 ArgumentError => e
            dispatch(
              'onLibraryActionResult',
              {
                ok: false,
                action: 'import',
                cancelled: false,
                on_conflict: on_conflict,
                request_id: request_id,
                message: e.message
              }
            )
          rescue StandardError => e
            dispatch(
              'onLibraryActionResult',
              {
                ok: false,
                action: 'import',
                cancelled: false,
                on_conflict: on_conflict,
                request_id: request_id,
                message: "Unexpected import error: #{e.message}"
              }
            )
          end

          def dispatch_user_presets_error(action:, kind:, request_id:, message:)
            dispatch(
              'onUserPresets',
              {
                ok: false,
                action: action,
                kind: kind,
                request_id: request_id,
                presets: safe_user_presets_payload,
                message: message
              }
            )
          end

          def dispatch_user_preset_load_error(kind:, identifier:, request_id:, message:)
            dispatch(
              'onUserPresetLoaded',
              {
                ok: false,
                kind: kind,
                identifier: identifier,
                request_id: request_id,
                preset: nil,
                spec: nil,
                message: message
              }
            )
          end

          def parse_optional_envelope(raw_payload, allowed_keys:, label:, error_message:)
            return {} if raw_payload.nil?
            return { request_id: raw_payload } if raw_payload.is_a?(Integer) && allowed_keys.include?(:request_id)
            return {} if raw_payload.is_a?(String) && raw_payload.strip.empty?

            parse_required_envelope(
              raw_payload,
              allowed_keys: allowed_keys,
              label: label,
              error_message: error_message
            )
          end

          def parse_required_envelope(raw_payload, allowed_keys:, label:, error_message:)
            raw_hash = parse_json_hash(raw_payload, error_message)
            envelope = Core::Schema::AssemblySpec::Coercion.symbolize_hash(raw_hash, label)
            Core::Schema::AssemblySpec::Coercion.reject_unknown_keys!(envelope, allowed_keys, label.downcase)
            envelope
          end

          def normalize_draw_mode!(raw_mode)
            value = raw_mode.is_a?(Symbol) ? raw_mode.to_s : raw_mode
            unless value.is_a?(String) && %w[profile assembly].include?(value)
              raise ArgumentError, "Draw mode must be 'profile' or 'assembly'."
            end

            value
          end

          def normalize_preset_kind!(raw_kind)
            value = raw_kind.is_a?(Symbol) ? raw_kind.to_s : raw_kind
            unless value.is_a?(String) && Core::Library::PresetStore::VALID_KINDS.include?(value)
              raise ArgumentError, "Unsupported preset kind: #{raw_kind.inspect}"
            end

            value
          end

          def normalize_export_kinds!(raw_kinds)
            return Core::Library::PresetStore::VALID_KINDS if raw_kinds.nil?

            unless raw_kinds.is_a?(Array) && !raw_kinds.empty?
              raise ArgumentError, 'Export kinds must be a non-empty array.'
            end

            raw_kinds.map { |item| normalize_preset_kind!(item) }.uniq
          end

          def normalize_conflict_mode!(raw_mode)
            return 'skip' if raw_mode.nil?

            value = raw_mode.is_a?(Symbol) ? raw_mode.to_s : raw_mode
            unless value.is_a?(String) && Core::Library::PresetStore::CONFLICT_MODES.include?(value)
              raise ArgumentError, "Unsupported conflict mode: #{raw_mode.inspect}"
            end

            value
          end

          def require_preset_identifier!(raw_id)
            unless raw_id.is_a?(String) && !raw_id.strip.empty?
              raise ArgumentError, 'Preset identifier must be a non-empty String.'
            end

            raw_id
          end

          def parse_preset_spec_hash(raw_spec)
            parse_json_hash(raw_spec, 'Preset spec must be a JSON object.')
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
            bridge_request_id = validate_optional_request_id(raw_request_id)
            if raw_preset.is_a?(Hash) || (raw_preset.is_a?(String) && raw_preset.lstrip.start_with?('{'))
              raw_hash = parse_json_hash(raw_preset, 'Assembly preset payload must be a JSON object.')
              envelope = Core::Schema::AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Assembly preset')
              Core::Schema::AssemblySpec::Coercion.reject_unknown_keys!(
                envelope,
                %i[preset_name request_id],
                'assembly preset'
              )
              payload_request_id =
                if envelope.key?(:request_id)
                  validate_optional_request_id(envelope[:request_id])
                end
              return [envelope[:preset_name], merge_request_ids!(bridge_request_id, payload_request_id)]
            end

            [raw_preset, bridge_request_id]
          end

          def merge_request_ids!(bridge_id, payload_id)
            if !bridge_id.nil? && !payload_id.nil? && bridge_id != payload_id
              raise ArgumentError, 'Mismatched request_id between bridge argument and payload.'
            end

            payload_id.nil? ? bridge_id : payload_id
          end

          def safe_bridge_request_id(raw_payload, raw_request_id)
            return raw_request_id if raw_request_id.is_a?(Integer)
            return nil unless raw_payload.is_a?(Hash)

            candidate = raw_payload.key?('request_id') ? raw_payload['request_id'] : raw_payload[:request_id]
            candidate.is_a?(Integer) ? candidate : nil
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
