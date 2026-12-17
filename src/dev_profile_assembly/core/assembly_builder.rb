# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      Sketchup.require 'dev_profile_assembly/core/schema/profile_spec' unless defined?(Schema::ProfileSpec)
      Sketchup.require 'dev_profile_assembly/core/schema/assembly_spec' unless defined?(Schema::AssemblySpec)
      Sketchup.require 'dev_profile_assembly/core/schema/attribute_store' unless defined?(Schema::AttributeStore)
      Sketchup.require 'dev_profile_assembly/core/geometry/path_extractor' unless defined?(Geometry::PathExtractor)
      Sketchup.require 'dev_profile_assembly/core/geometry/miter_sweep' unless defined?(Geometry::MiterSweep)
      Sketchup.require 'dev_profile_assembly/core/geometry/path_sampler' unless defined?(Geometry::PathSampler)
      Sketchup.require 'dev_profile_assembly/core/geometry/component_placer' unless defined?(Geometry::ComponentPlacer)
      Sketchup.require 'dev_profile_assembly/core/geometry/span_builder' unless defined?(Geometry::SpanBuilder)

      # Top-level Milestone 2 orchestrator. Owns the single outer undo
      # transaction while delegating geometry creation to the sub-builders.
      module AssemblyBuilder
        BUILD_OPERATION = 'Profile Assembly: Build Assembly'
        REBUILD_OPERATION = 'Profile Assembly: Rebuild Assembly'
        MIN_FEATURE_SIZE_IN = 0.001
        CYLINDER_SEGMENTS = 24

        class << self
          def build_from_selection(model, assembly_spec)
            validate_model!(model)
            build_from_edges(model, model.selection.to_a, assembly_spec)
          end

          def build_from_edges(model, edges, assembly_spec)
            validate_model!(model)
            validate_assembly_spec!(assembly_spec)
            path_data = Geometry::PathExtractor.extract(edges)
            build_from_path(model, path_data, assembly_spec)
          end

          def build_from_path(model, path_data, assembly_spec)
            validate_model!(model)
            validate_path_data!(path_data)
            validate_assembly_spec!(assembly_spec)

            plans = preflight_plans(model, path_data, assembly_spec)

            run_transaction(model, BUILD_OPERATION) do
              root_group = model.active_entities.add_group
              raise Geometry::GeometryError, 'Could not create assembly root group.' unless root_group&.valid?

              counts = build_members(root_group, model, assembly_spec, plans)
              ensure_geometry_present!(counts)
              apply_assembly_properties(root_group, model, assembly_spec)
              Schema::AttributeStore.save_assembly(
                root_group, assembly_spec, path_data.points, closed: path_data.closed
              )
              build_result(root_group, counts, path_data.closed)
            end
          end

          def rebuild_group(model, group, assembly_spec = nil)
            validate_model!(model)
            validate_group!(model, group)

            loaded = Schema::AttributeStore.load_assembly(group)
            raise Geometry::GeometryError, 'Group does not contain valid assembly metadata.' if loaded.nil?

            effective_spec = assembly_spec.nil? ? loaded[:assembly_spec] : assembly_spec
            validate_assembly_spec!(effective_spec)

            path_data = reconstruct_path_data(loaded[:path_points_mm], loaded[:closed])
            plans = preflight_plans(model, path_data, effective_spec)

            run_transaction(model, REBUILD_OPERATION) do
              clear_group_entities!(group)
              counts = build_members(group, model, effective_spec, plans)
              ensure_geometry_present!(counts)
              apply_assembly_properties(group, model, effective_spec)
              Schema::AttributeStore.save_assembly(
                group, effective_spec, path_data.points, closed: path_data.closed
              )
              build_result(group, counts, path_data.closed)
            end
          end

          private

          def validate_model!(model)
            return if model.is_a?(Sketchup::Model)

            raise Geometry::GeometryError, 'Expected a Sketchup::Model.'
          end

          def validate_group!(model, group)
            unless group.is_a?(Sketchup::Group) && group.valid?
              raise Geometry::GeometryError, 'Expected a valid Sketchup::Group.'
            end
            return unless group.respond_to?(:model)

            raise Geometry::GeometryError, 'Group belongs to a different model.' unless group.model == model
          end

          def validate_assembly_spec!(assembly_spec)
            unless assembly_spec.is_a?(Schema::AssemblySpec)
              raise Schema::AssemblySpec::ValidationError, 'Expected an AssemblySpec.'
            end

            assembly_spec.validate!
          end

          def validate_path_data!(path_data)
            return if path_data.is_a?(Geometry::PathData)

            raise Geometry::GeometryError, 'Expected PathData.'
          end

          def preflight_plans(model, path_data, assembly_spec)
            validate_path_storage!(path_data)
            profile_plans = preflight_profile_plans(path_data, assembly_spec)
            component_plans, stations_by_member = preflight_component_plans(model, path_data, assembly_spec)
            span_plans = preflight_span_plans(path_data, assembly_spec, stations_by_member)
            { profiles: profile_plans, components: component_plans, spans: span_plans }
          end

          def validate_path_storage!(path_data)
            points = path_data.points
            unless points.is_a?(Array) && points.all? { |point| finite_point?(point) }
              raise Geometry::GeometryError, 'Path requires finite Point3d coordinates.'
            end

            points_mm = points.map do |point|
              [point.x.to_mm.round(6), point.y.to_mm.round(6), point.z.to_mm.round(6)]
            end
            return if Schema::AttributeStore.send(:valid_path_points_mm_v2?, points_mm, closed: path_data.closed)

            raise Geometry::GeometryError, 'Path vertices are too close to store distinctly.'
          end

          def finite_point?(point)
            point.is_a?(Geom::Point3d) && [point.x, point.y, point.z].all? { |value| value.to_f.finite? }
          end

          def preflight_profile_plans(path_data, assembly_spec)
            assembly_spec.profile_members.filter_map do |member|
              next unless member.enabled

              trimmed_path = Geometry::PathSampler.trim_path(
                path_data,
                start_setback_mm: member.start_setback_mm,
                end_setback_mm: member.end_setback_mm
              )
              effective_spec = effective_profile_spec(member, assembly_spec)
              effective_spec.validate!
              effective_spec.to_local_points_in
              { member: member, path: trimmed_path, profile_spec: effective_spec }
            end
          end

          def effective_profile_spec(member, assembly_spec)
            base_profile = member.profile_spec
            attributes = base_profile.to_h
            attributes['offset_x_mm'] = base_profile.offset_x_mm + member.lateral_offset_mm
            attributes['offset_y_mm'] = base_profile.offset_y_mm + member.vertical_offset_mm
            attributes['material_name'] = if base_profile.material_name.empty?
                                            assembly_spec.material_name
                                          else
                                            base_profile.material_name
                                          end
            attributes['tag_name'] = if base_profile.tag_name.empty?
                                       assembly_spec.tag_name
                                     else
                                       base_profile.tag_name
                                     end
            attributes['soften_angle_deg'] = assembly_spec.soften_angle_deg
            Schema::ProfileSpec.from_hash(attributes)
          end

          def preflight_component_plans(model, path_data, assembly_spec)
            stations_by_member = {}
            plans = assembly_spec.component_members.filter_map do |member|
              next unless member.enabled

              stations = Geometry::PathSampler.sample_stations(path_data, member)
              stations_by_member[member.member_name] = stations
              preflight_component!(model, member)
              next if stations.empty?

              { member: member, stations: stations }
            end
            [plans, stations_by_member]
          end

          def preflight_component!(model, member)
            if member.source_type == 'definition'
              preflight_definition!(model, member.definition_name)
            else
              preflight_parametric_dimensions!(member)
            end
          end

          def preflight_definition!(model, definition_name)
            definition = model.definitions[definition_name]
            if definition.nil? || !definition.valid? || definition.group? || definition.image?
              raise Geometry::GeometryError,
                    "Component definition '#{definition_name}' is missing or invalid."
            end
          end

          def preflight_parametric_dimensions!(member)
            width_in = member.width_mm.mm.to_f
            depth_in = member.depth_mm.mm.to_f
            height_in = member.height_mm.mm.to_f
            unless [width_in, depth_in, height_in].all?(&:finite?)
              raise Geometry::GeometryError, 'Parametric component dimensions must be finite.'
            end

            if [width_in, depth_in, height_in].any? { |value| value <= MIN_FEATURE_SIZE_IN }
              raise Geometry::GeometryError,
                    'Parametric component dimensions must exceed SketchUp tolerance (0.001 in).'
            end
            return unless member.source_type == 'parametric_cylinder'

            chord_in = minimum_cylinder_chord_in(width_in / 2.0, depth_in / 2.0)
            return if chord_in > MIN_FEATURE_SIZE_IN

            raise Geometry::GeometryError,
                  'Parametric cylinder ring chord must exceed SketchUp tolerance (0.001 in).'
          end

          def minimum_cylinder_chord_in(radius_x, radius_y)
            step = 2.0 * Math::PI / CYLINDER_SEGMENTS
            points = Array.new(CYLINDER_SEGMENTS) do |index|
              angle = step * index
              [radius_x * Math.cos(angle), radius_y * Math.sin(angle)]
            end
            points.each_with_index.map do |point, index|
              following = points[(index + 1) % points.size]
              Math.hypot(following[0] - point[0], following[1] - point[1])
            end.min
          end

          def preflight_span_plans(path_data, assembly_spec, stations_by_member)
            assembly_spec.span_members.filter_map do |member|
              next unless member.enabled

              source_name = member.source_component_member
              source_stations = source_name.empty? ? nil : stations_by_member[source_name]
              intervals = Geometry::PathSampler.sample_span_intervals(
                path_data,
                stations: source_stations,
                clear_gap_mm: member.clear_gap_mm
              )
              preflight_span!(member, assembly_spec)
              { member: member, intervals: intervals }
            end
          end

          def preflight_span!(member, assembly_spec)
            return unless member.span_type == 'custom_profile'

            profile = member.profile_spec
            if profile.nil?
              raise Geometry::GeometryError, 'Expected a ProfileSpec for custom_profile.'
            end

            profile.validate!
            effective = Schema::ProfileSpec.from_hash(
              profile.to_h.merge('soften_angle_deg' => assembly_spec.soften_angle_deg)
            )
            effective.validate!
          rescue Schema::ProfileSpec::ValidationError => e
            raise Geometry::GeometryError, e.message
          end

          def build_members(target_group, model, assembly_spec, plans)
            counts = { profile_count: 0, component_count: 0, span_count: 0, face_count: 0 }
            build_profiles(target_group, model, plans[:profiles], counts)
            build_components(target_group, model, assembly_spec, plans[:components], counts)
            build_spans(target_group, model, assembly_spec, plans[:spans], counts)
            counts
          end

          def build_profiles(target_group, model, profile_plans, counts)
            profile_plans.each do |plan|
              result = Geometry::MiterSweep.build_into(
                target_group.entities,
                model,
                plan[:path],
                plan[:profile_spec],
                save_metadata: false,
                group_name: "Profile: #{plan[:member].member_name}"
              )
              counts[:profile_count] += 1 if result[:group]
              counts[:face_count] += result[:face_count].to_i
            end
          end

          def build_components(target_group, model, assembly_spec, component_plans, counts)
            component_plans.each do |plan|
              result = Geometry::ComponentPlacer.build_into(
                target_group.entities,
                model,
                plan[:stations],
                plan[:member],
                assembly_material_name: assembly_spec.material_name,
                assembly_tag_name: assembly_spec.tag_name,
                group_name: "Component: #{plan[:member].member_name}"
              )
              counts[:component_count] += result[:instance_count].to_i
            end
          end

          def build_spans(target_group, model, assembly_spec, span_plans, counts)
            span_plans.each do |plan|
              result = Geometry::SpanBuilder.build_into(
                target_group.entities,
                model,
                plan[:intervals],
                plan[:member],
                soften_angle_deg: assembly_spec.soften_angle_deg,
                assembly_material_name: assembly_spec.material_name,
                assembly_tag_name: assembly_spec.tag_name,
                group_name: "Span: #{plan[:member].member_name}"
              )
              counts[:span_count] += result[:span_count].to_i
              counts[:face_count] += result[:face_count].to_i
            end
          end

          def ensure_geometry_present!(counts)
            return if counts[:profile_count].positive? ||
                      counts[:component_count].positive? ||
                      counts[:span_count].positive?

            raise Geometry::GeometryError, 'Assembly produced no geometry.'
          end

          def apply_assembly_properties(group, model, assembly_spec)
            group.name = "Assembly: #{assembly_spec.assembly_name}"
            apply_material(group, model, assembly_spec.material_name)
            apply_tag(group, model, assembly_spec.tag_name)
          end

          def apply_material(group, model, material_name)
            material = nil
            if !material_name.empty? && model.respond_to?(:materials)
              materials = model.materials
              material = materials[material_name] if materials.respond_to?(:[])
            end
            group.material = material
          end

          def apply_tag(group, model, tag_name)
            return unless model.respond_to?(:layers)

            layers = model.layers
            if tag_name.empty?
              assign_default_layer(group, layers)
            elsif layers.respond_to?(:add)
              group.layer = layers.add(tag_name)
            end
          end

          def assign_default_layer(group, layers)
            return unless layers.respond_to?(:[])

            default_layer = layers[0]
            return if default_layer.nil?
            return if default_layer.respond_to?(:valid?) && !default_layer.valid?

            group.layer = default_layer
          end

          def reconstruct_path_data(points_mm, closed)
            points = points_mm.map do |x_mm, y_mm, z_mm|
              Geom::Point3d.new(x_mm.mm.to_f, y_mm.mm.to_f, z_mm.mm.to_f)
            end
            segment_count = closed ? points.size : points.size - 1
            Geometry::PathData.new(points: points, closed: closed, segment_count: segment_count)
          end

          def clear_group_entities!(group)
            entities = group.entities
            if entities.respond_to?(:clear!)
              cleared = entities.clear!
              raise Geometry::GeometryError, 'Could not clear group entities.' unless cleared
            elsif entities.respond_to?(:erase_entities)
              entities.erase_entities(entities.to_a)
            else
              raise Geometry::GeometryError, 'Group entities cannot be cleared.'
            end
            return if entities_empty?(entities)

            raise Geometry::GeometryError, 'Could not clear group entities.'
          end

          def entities_empty?(entities)
            if entities.respond_to?(:empty?)
              entities.empty?
            elsif entities.respond_to?(:to_a)
              entities.to_a.empty?
            elsif entities.respond_to?(:size)
              entities.size.zero?
            else
              false
            end
          end

          def build_result(group, counts, closed)
            {
              group: group,
              profile_count: counts[:profile_count],
              component_count: counts[:component_count],
              span_count: counts[:span_count],
              face_count: counts[:face_count],
              closed: closed,
              schema_version: Schema::AttributeStore::SCHEMA_VERSION_V2
            }
          end

          def run_transaction(model, operation_name)
            started = false
            started = model.start_operation(operation_name, true)
            raise Geometry::GeometryError, "Could not start operation: #{operation_name}" unless started

            result = yield
            unless model.commit_operation
              raise Geometry::GeometryError, "Could not commit operation: #{operation_name}"
            end

            result
          rescue StandardError
            model.abort_operation if started
            raise
          end
        end
      end
    end
  end
end
