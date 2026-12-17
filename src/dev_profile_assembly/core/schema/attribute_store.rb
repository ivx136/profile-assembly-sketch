# frozen_string_literal: true

require 'json'

module DevName
  module ProfileAssembly
    module Core
      module Schema
        # Persists and restores Profile Assembly metadata on a root Sketchup::Group.
        module AttributeStore
          DICTIONARY_NAME = 'DevName_ProfileAssembly'
          SCHEMA_VERSION = '1.0'
          SCHEMA_VERSION_V2 = '2.0'
          KIND_ASSEMBLY = 'assembly'
          SEGMENT_TOL_MM = 0.03
          SEGMENT_TOL_MM_SQ = SEGMENT_TOL_MM * SEGMENT_TOL_MM
          V2_COORD_SCALE = 1_000_000
          V2_SEGMENT_TOL_UM = (SEGMENT_TOL_MM * V2_COORD_SCALE).round
          V2_SEGMENT_TOL_UM_SQ = V2_SEGMENT_TOL_UM * V2_SEGMENT_TOL_UM
          REQUIRED_PROFILE_KEYS = ProfileSpec::DEFAULT_ATTRIBUTES.keys.map(&:to_s).freeze

          module_function

          # Caller must invoke save inside an active model.start_operation transaction
          # so metadata writes undo atomically with the generated geometry.
          def save(group, profile_spec, path_points_in, closed:)
            raise ArgumentError, 'Expected Sketchup::Group' unless group.is_a?(Sketchup::Group) && group.valid?

            dict = group.attribute_dictionary(DICTIONARY_NAME, true)
            points_mm = path_points_in.map do |pt|
              [pt.x.to_mm.round(6), pt.y.to_mm.round(6), pt.z.to_mm.round(6)]
            end

            dict['schema_version'] = SCHEMA_VERSION
            dict['profile_json'] = profile_spec.to_json
            dict['path_points_mm'] = JSON.generate(points_mm)
            dict['closed'] = closed ? true : false
            dict
          end

          def save_assembly(group, assembly_spec, path_points_in, closed:)
            unless group.is_a?(Sketchup::Group) && group.valid?
              raise ArgumentError, 'Expected Sketchup::Group'
            end
            unless assembly_spec.is_a?(AssemblySpec)
              raise ArgumentError, 'Expected an AssemblySpec.'
            end

            assembly_spec.validate!
            dict = group.attribute_dictionary(DICTIONARY_NAME, true)
            points_mm = path_points_in.map do |pt|
              [pt.x.to_mm.round(6), pt.y.to_mm.round(6), pt.z.to_mm.round(6)]
            end

            dict['schema_version'] = SCHEMA_VERSION_V2
            dict['kind'] = KIND_ASSEMBLY
            dict['assembly_json'] = assembly_spec.to_json
            dict['path_points_mm'] = JSON.generate(points_mm)
            dict['closed'] = closed ? true : false
            dict
          end

          def load(group)
            return nil unless profile_assembly?(group)

            dict = group.attribute_dictionary(DICTIONARY_NAME, false)
            schema_version = dict['schema_version']
            closed = dict['closed']
            profile_json = dict['profile_json']
            path_json = dict['path_points_mm']
            return nil unless schema_version == SCHEMA_VERSION
            return nil unless [true, false].include?(closed)
            return nil unless profile_json.is_a?(String) && path_json.is_a?(String)

            parsed_profile = JSON.parse(profile_json)
            return nil unless valid_profile_payload?(parsed_profile)

            profile_spec = ProfileSpec.from_hash(parsed_profile)
            profile_spec.validate!

            path_points_mm = JSON.parse(path_json)
            return nil unless valid_path_points_mm?(path_points_mm, closed: closed)

            {
              schema_version: schema_version,
              profile_spec: profile_spec,
              path_points_mm: path_points_mm,
              closed: closed
            }
          rescue ProfileSpec::ValidationError, JSON::ParserError
            nil
          end

          def profile_assembly?(entity)
            return false unless entity.is_a?(Sketchup::Group) && entity.valid?

            dict = entity.attribute_dictionary(DICTIONARY_NAME, false)
            return false if dict.nil?

            profile_json = dict['profile_json']
            profile_json.is_a?(String) && !profile_json.empty?
          end

          def assembly_group?(entity)
            return false unless entity.is_a?(Sketchup::Group) && entity.valid?

            dict = entity.attribute_dictionary(DICTIONARY_NAME, false)
            return false if dict.nil?

            dict['kind'] == KIND_ASSEMBLY &&
              dict['schema_version'] == SCHEMA_VERSION_V2 &&
              dict['assembly_json'].is_a?(String) &&
              !dict['assembly_json'].empty?
          end

          def load_assembly(group)
            return nil unless assembly_group?(group)

            dict = group.attribute_dictionary(DICTIONARY_NAME, false)
            closed = dict['closed']
            assembly_json = dict['assembly_json']
            path_json = dict['path_points_mm']
            return nil unless [true, false].include?(closed)

            assembly_spec = AssemblySpec.from_json(assembly_json).validate!
            path_text = AssemblySpec::Coercion.json_text(path_json, 'path_points_mm')
            path_points_mm = JSON.parse(path_text)
            return nil unless valid_path_points_mm_v2?(path_points_mm, closed: closed)

            {
              schema_version: SCHEMA_VERSION_V2,
              kind: KIND_ASSEMBLY,
              assembly_spec: assembly_spec,
              path_points_mm: path_points_mm,
              closed: closed
            }
          rescue AssemblySpec::ValidationError, ProfileSpec::ValidationError,
                 JSON::ParserError, ArgumentError, TypeError, EncodingError
            nil
          end

          def load_any(group)
            if assembly_group?(group)
              load_assembly(group)
            elsif profile_assembly?(group)
              load(group)
            end
          end

          def valid_path_points_mm_v2?(points, closed:)
            return false unless points.is_a?(Array)

            min_points = closed ? 3 : 2
            return false if points.size < min_points

            micro_points = points.map { |pt| micro_point_v2(pt) }
            return false if micro_points.any?(&:nil?)

            # All pairs include consecutive vertices and the closing segment.
            !duplicate_vertices_v2?(points, micro_points)
          end
          private_class_method :valid_path_points_mm_v2?

          def micro_point_v2(point)
            return nil unless point.is_a?(Array) && point.size == 3

            point.map do |coord|
              return nil unless coord.is_a?(Numeric)

              float = Float(coord)
              return nil unless float.finite?

              (float.to_r * V2_COORD_SCALE).round
            end
          rescue ArgumentError, RangeError, TypeError
            nil
          end
          private_class_method :micro_point_v2

          def duplicate_vertices_v2?(points, micro_points)
            micro_points.each_with_index do |pt_a, idx_a|
              ((idx_a + 1)...micro_points.size).each do |idx_b|
                return true if distance_sq_um_v2(pt_a, micro_points[idx_b]) <= V2_SEGMENT_TOL_UM_SQ
                # Extra decimal places can put the original points closer than their rounded values.
                return true if distance_sq_mm(points[idx_a], points[idx_b]) <= SEGMENT_TOL_MM_SQ
              end
            end
            false
          end
          private_class_method :duplicate_vertices_v2?

          def distance_sq_um_v2(pt_a, pt_b)
            dx = pt_b[0] - pt_a[0]
            dy = pt_b[1] - pt_a[1]
            dz = pt_b[2] - pt_a[2]
            (dx * dx) + (dy * dy) + (dz * dz)
          end
          private_class_method :distance_sq_um_v2

          def valid_profile_payload?(payload)
            return false unless payload.is_a?(Hash)
            return false unless REQUIRED_PROFILE_KEYS.all? { |key| payload.key?(key) }
            return false unless [true, false].include?(payload['mirror_x'])
            return false unless [true, false].include?(payload['cap_ends'])

            string_keys = %w[profile_name preset anchor material_name tag_name]
            return false unless string_keys.all? { |key| payload[key].is_a?(String) }

            payload['points_mm'].is_a?(Array)
          end
          private_class_method :valid_profile_payload?

          def valid_path_points_mm?(points, closed:)
            return false unless points.is_a?(Array)

            min_points = closed ? 3 : 2
            return false if points.size < min_points
            return false unless points.all? { |pt| valid_point_3d?(pt) }
            return false if duplicate_vertices?(points)

            segment_count = closed ? points.size : points.size - 1
            segment_count.times.all? do |idx|
              p1 = points[idx]
              p2 = points[(idx + 1) % points.size]
              distance_sq_mm(p1, p2) > SEGMENT_TOL_MM_SQ
            end
          end
          private_class_method :valid_path_points_mm?

          def duplicate_vertices?(points)
            points.each_with_index do |pt_a, idx_a|
              ((idx_a + 1)...points.size).each do |idx_b|
                return true if distance_sq_mm(pt_a, points[idx_b]) <= SEGMENT_TOL_MM_SQ
              end
            end
            false
          end
          private_class_method :duplicate_vertices?

          def valid_point_3d?(point)
            point.is_a?(Array) && point.size == 3 &&
              point.all? { |coord| coord.is_a?(Numeric) && coord.finite? }
          end
          private_class_method :valid_point_3d?

          def distance_sq_mm(pt_a, pt_b)
            dx = pt_b[0] - pt_a[0]
            dy = pt_b[1] - pt_a[1]
            dz = pt_b[2] - pt_a[2]
            (dx * dx) + (dy * dy) + (dz * dz)
          end
          private_class_method :distance_sq_mm
        end
      end
    end
  end
end
