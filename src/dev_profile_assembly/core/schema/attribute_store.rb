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
          SEGMENT_TOL_MM = 0.03
          SEGMENT_TOL_MM_SQ = SEGMENT_TOL_MM * SEGMENT_TOL_MM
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
