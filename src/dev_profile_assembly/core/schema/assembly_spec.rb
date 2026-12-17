# frozen_string_literal: true

require 'json'

module DevName
  module ProfileAssembly
    module Core
      module Schema
        # Shared coercion helpers for strict Milestone 2 schema parsing.
        class AssemblySpec
          class ValidationError < StandardError; end

          module Coercion
            UNSET = Object.new.freeze
            PROFILE_STRING_KEYS = %w[profile_name preset anchor material_name tag_name].freeze
            PROFILE_BOOLEAN_KEYS = %w[mirror_x cap_ends].freeze
            PROFILE_NUMERIC_KEYS = %w[
              width_mm height_mm thickness_mm offset_x_mm offset_y_mm rotation_deg soften_angle_deg
            ].freeze

            module_function

            def symbolize_hash(raw_hash, label)
              unless raw_hash.is_a?(Hash)
                raise ValidationError, "#{label} attributes must be a Hash."
              end

              raw_hash.each_with_object({}) do |(key, value), result|
                unless key.is_a?(String) || key.is_a?(Symbol)
                  raise ValidationError, "#{label} attribute keys must be strings or symbols: #{key.inspect}"
                end

                symbol = key.to_sym
                if result.key?(symbol)
                  raise ValidationError, "Duplicate #{label} attribute key: #{symbol}"
                end

                result[symbol] = value
              end
            end

            def reject_unknown_keys!(hash, allowed_keys, label)
              unknown_keys = hash.keys - allowed_keys
              return if unknown_keys.empty?

              raise ValidationError, "Unknown #{label} attribute(s): #{unknown_keys.join(', ')}"
            end

            def string_value(value, field)
              raise ValidationError, "#{field} must be a String." unless value.is_a?(String)

              normalized = utf8_string(value, field)
              normalized.freeze
            end

            def utf8_string(value, field)
              if value.encoding == Encoding::UTF_8 || value.encoding == Encoding::BINARY
                candidate = value.dup.force_encoding(Encoding::UTF_8)
                unless candidate.valid_encoding?
                  raise ValidationError, "#{field} must be valid UTF-8."
                end

                return candidate
              end

              begin
                value.encode(Encoding::UTF_8)
              rescue EncodingError => e
                raise ValidationError, "#{field} must be valid UTF-8: #{e.message}"
              end
            end

            def json_text(value, label)
              raise ValidationError, "#{label} must be a String." unless value.is_a?(String)

              candidate = value.dup.force_encoding(Encoding::UTF_8)
              unless candidate.valid_encoding?
                raise ValidationError, "#{label} must be valid UTF-8 JSON."
              end

              # Older JSON parsers silently drop the backslash in unknown escapes.
              candidate.scan(%r{\\(?:["\\/bfnrt]|u\h{4})?}) do |escape|
                raise ValidationError, "#{label} contains an invalid JSON escape." if escape == '\\'
              end

              candidate
            end

            def boolean_value(value, field)
              return value if value == true || value == false

              raise ValidationError, "#{field} must be a boolean."
            end

            def float_value(value, field)
              unless value.is_a?(Numeric) && value.finite?
                raise ValidationError, "#{field} must be a finite number."
              end

              result = Float(value)
              raise ValidationError, "#{field} must be a finite number." unless result.finite?

              result
            rescue ArgumentError, RangeError, TypeError
              raise ValidationError, "#{field} must be a finite number."
            end

            def enum_value(value, valid_values, field)
              value = string_value(value, field)
              return value if valid_values.include?(value)

              raise ValidationError, "Unsupported #{field}: #{value}"
            end

            def profile_spec_value(value, field, allow_nil: false)
              return nil if allow_nil && value.nil?

              source = case value
                       when ProfileSpec then validate_profile_spec!(value, field).to_h
                       when Hash then value
                       else
                         suffix = allow_nil ? ' or nil' : ''
                         raise ValidationError, "#{field} must be a ProfileSpec#{suffix}."
                       end

              validated = validate_profile_payload!(source, field)
              ProfileSpec.from_hash(deep_copy(validated))
            rescue ProfileSpec::ValidationError => e
              raise ValidationError, "Invalid #{field}: #{e.message}"
            end

            def validate_profile_payload!(raw_hash, label)
              hash = symbolize_hash(raw_hash, label)
              reject_unknown_keys!(hash, ProfileSpec::DEFAULT_ATTRIBUTES.keys, label)
              hash.each_with_object({}) do |(key, value), normalized|
                key_name = key.to_s
                field = "#{label}.#{key_name}"
                normalized[key] = if PROFILE_STRING_KEYS.include?(key_name)
                                    string_value(value, field)
                                  elsif PROFILE_BOOLEAN_KEYS.include?(key_name)
                                    boolean_value(value, field)
                                  elsif PROFILE_NUMERIC_KEYS.include?(key_name)
                                    float_value(value, field)
                                  elsif key_name == 'points_mm'
                                    normalize_profile_points_payload!(value, field)
                                  end
              end
            end

            def normalize_profile_points_payload!(value, label)
              unless value.is_a?(Array)
                raise ValidationError, "#{label} must be an Array of [x_mm, y_mm] pairs."
              end

              value.map do |point|
                unless point.is_a?(Array) && point.size == 2
                  raise ValidationError, "#{label} must contain [x_mm, y_mm] pairs."
                end

                [float_value(point[0], "#{label} x"), float_value(point[1], "#{label} y")]
              end
            end

            def validate_profile_spec!(profile_spec, field)
              profile_spec.validate!
              profile_spec
            rescue ProfileSpec::ValidationError => e
              raise ValidationError, "Invalid #{field}: #{e.message}"
            end

            def copy_profile_spec(profile_spec)
              ProfileSpec.from_hash(deep_copy(profile_spec.to_h))
            end

            def profile_spec_payload(profile_spec)
              deep_copy(profile_spec.to_h)
            end

            def deep_copy(value)
              case value
              when Hash
                value.each_with_object({}) do |(key, item), copy|
                  copy[deep_copy(key)] = deep_copy(item)
                end
              when Array
                value.map { |item| deep_copy(item) }
              when String
                value.dup
              else
                value
              end
            end

            def validate_finite!(value, field)
              return if value.is_a?(Numeric) && value.finite?

              raise ValidationError, "#{field} must be finite."
            end

            def validate_positive!(value, field)
              validate_finite!(value, field)
              return if value > 0.0

              raise ValidationError, "#{field} must be > 0."
            end

            def validate_non_negative!(value, field)
              validate_finite!(value, field)
              return unless value.negative?

              raise ValidationError, "#{field} must be >= 0."
            end
          end
        end

        # One swept profile member inside an assembly.
        class ProfileMemberSpec
          DEFAULT_ATTRIBUTES = {
            member_name: 'Profile Member',
            enabled: true,
            profile_spec: nil,
            start_setback_mm: 0.0,
            end_setback_mm: 0.0,
            lateral_offset_mm: 0.0,
            vertical_offset_mm: 0.0
          }.freeze

          attr_reader :member_name, :enabled, :start_setback_mm,
                      :end_setback_mm, :lateral_offset_mm, :vertical_offset_mm

          def self.from_hash(raw_hash)
            hash = AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Profile member')
            AssemblySpec::Coercion.reject_unknown_keys!(hash, DEFAULT_ATTRIBUTES.keys, 'profile member')
            args = DEFAULT_ATTRIBUTES.merge(hash)
            args.delete(:profile_spec) unless hash.key?(:profile_spec)
            new(**args)
          end

          def initialize(
            member_name: DEFAULT_ATTRIBUTES[:member_name],
            enabled: DEFAULT_ATTRIBUTES[:enabled],
            profile_spec: AssemblySpec::Coercion::UNSET,
            start_setback_mm: DEFAULT_ATTRIBUTES[:start_setback_mm],
            end_setback_mm: DEFAULT_ATTRIBUTES[:end_setback_mm],
            lateral_offset_mm: DEFAULT_ATTRIBUTES[:lateral_offset_mm],
            vertical_offset_mm: DEFAULT_ATTRIBUTES[:vertical_offset_mm]
          )
            coercion = AssemblySpec::Coercion
            @member_name = coercion.string_value(member_name, 'member_name')
            @enabled = coercion.boolean_value(enabled, 'enabled')
            @profile_spec = if profile_spec.equal?(coercion::UNSET)
                              ProfileSpec.new
                            else
                              coercion.profile_spec_value(profile_spec, 'profile_spec')
                            end
            @start_setback_mm = coercion.float_value(start_setback_mm, 'start_setback_mm')
            @end_setback_mm = coercion.float_value(end_setback_mm, 'end_setback_mm')
            @lateral_offset_mm = coercion.float_value(lateral_offset_mm, 'lateral_offset_mm')
            @vertical_offset_mm = coercion.float_value(vertical_offset_mm, 'vertical_offset_mm')
          end

          def profile_spec
            AssemblySpec::Coercion.copy_profile_spec(@profile_spec)
          end

          def validate!
            coercion = AssemblySpec::Coercion
            coercion.validate_profile_spec!(@profile_spec, 'profile_spec')
            coercion.validate_non_negative!(@start_setback_mm, 'start_setback_mm')
            coercion.validate_non_negative!(@end_setback_mm, 'end_setback_mm')
            coercion.validate_finite!(@lateral_offset_mm, 'lateral_offset_mm')
            coercion.validate_finite!(@vertical_offset_mm, 'vertical_offset_mm')
            self
          end

          def valid?
            validate!
            true
          rescue AssemblySpec::ValidationError
            false
          end

          def to_h
            {
              'member_name' => @member_name,
              'enabled' => @enabled,
              'profile_spec' => AssemblySpec::Coercion.profile_spec_payload(@profile_spec),
              'start_setback_mm' => @start_setback_mm,
              'end_setback_mm' => @end_setback_mm,
              'lateral_offset_mm' => @lateral_offset_mm,
              'vertical_offset_mm' => @vertical_offset_mm
            }
          end
        end

        # One repeated component member (post/cylinder/definition) in an assembly.
        class ComponentMemberSpec
          VALID_SOURCE_TYPES = %w[parametric_box parametric_cylinder definition].freeze
          VALID_SPACING_MODES = %w[max_spacing fixed_spacing corners_only].freeze

          DEFAULT_ATTRIBUTES = {
            member_name: 'Post',
            enabled: true,
            source_type: 'parametric_box',
            definition_name: '',
            width_mm: 80.0,
            depth_mm: 80.0,
            height_mm: 1000.0,
            spacing_mm: 1500.0,
            spacing_mode: 'max_spacing',
            place_at_start: true,
            place_at_end: true,
            place_at_corners: true,
            upright_z: true,
            lateral_offset_mm: 0.0,
            vertical_offset_mm: 0.0,
            rotation_deg: 0.0,
            material_name: '',
            tag_name: ''
          }.freeze

          attr_reader :member_name, :enabled, :source_type, :definition_name,
                      :width_mm, :depth_mm, :height_mm, :spacing_mm,
                      :spacing_mode, :place_at_start, :place_at_end,
                      :place_at_corners, :upright_z, :lateral_offset_mm,
                      :vertical_offset_mm, :rotation_deg, :material_name, :tag_name

          def self.from_hash(raw_hash)
            hash = AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Component member')
            AssemblySpec::Coercion.reject_unknown_keys!(hash, DEFAULT_ATTRIBUTES.keys, 'component member')
            new(**DEFAULT_ATTRIBUTES.merge(hash))
          end

          def initialize(
            member_name: DEFAULT_ATTRIBUTES[:member_name],
            enabled: DEFAULT_ATTRIBUTES[:enabled],
            source_type: DEFAULT_ATTRIBUTES[:source_type],
            definition_name: DEFAULT_ATTRIBUTES[:definition_name],
            width_mm: DEFAULT_ATTRIBUTES[:width_mm],
            depth_mm: DEFAULT_ATTRIBUTES[:depth_mm],
            height_mm: DEFAULT_ATTRIBUTES[:height_mm],
            spacing_mm: DEFAULT_ATTRIBUTES[:spacing_mm],
            spacing_mode: DEFAULT_ATTRIBUTES[:spacing_mode],
            place_at_start: DEFAULT_ATTRIBUTES[:place_at_start],
            place_at_end: DEFAULT_ATTRIBUTES[:place_at_end],
            place_at_corners: DEFAULT_ATTRIBUTES[:place_at_corners],
            upright_z: DEFAULT_ATTRIBUTES[:upright_z],
            lateral_offset_mm: DEFAULT_ATTRIBUTES[:lateral_offset_mm],
            vertical_offset_mm: DEFAULT_ATTRIBUTES[:vertical_offset_mm],
            rotation_deg: DEFAULT_ATTRIBUTES[:rotation_deg],
            material_name: DEFAULT_ATTRIBUTES[:material_name],
            tag_name: DEFAULT_ATTRIBUTES[:tag_name]
          )
            coercion = AssemblySpec::Coercion
            @member_name = coercion.string_value(member_name, 'member_name')
            @enabled = coercion.boolean_value(enabled, 'enabled')
            @source_type = coercion.string_value(source_type, 'source_type')
            @definition_name = coercion.string_value(definition_name, 'definition_name')
            @width_mm = coercion.float_value(width_mm, 'width_mm')
            @depth_mm = coercion.float_value(depth_mm, 'depth_mm')
            @height_mm = coercion.float_value(height_mm, 'height_mm')
            @spacing_mm = coercion.float_value(spacing_mm, 'spacing_mm')
            @spacing_mode = coercion.string_value(spacing_mode, 'spacing_mode')
            @place_at_start = coercion.boolean_value(place_at_start, 'place_at_start')
            @place_at_end = coercion.boolean_value(place_at_end, 'place_at_end')
            @place_at_corners = coercion.boolean_value(place_at_corners, 'place_at_corners')
            @upright_z = coercion.boolean_value(upright_z, 'upright_z')
            @lateral_offset_mm = coercion.float_value(lateral_offset_mm, 'lateral_offset_mm')
            @vertical_offset_mm = coercion.float_value(vertical_offset_mm, 'vertical_offset_mm')
            @rotation_deg = coercion.float_value(rotation_deg, 'rotation_deg')
            @material_name = coercion.string_value(material_name, 'material_name')
            @tag_name = coercion.string_value(tag_name, 'tag_name')
          end

          def validate!
            coercion = AssemblySpec::Coercion
            unless VALID_SOURCE_TYPES.include?(@source_type)
              raise AssemblySpec::ValidationError, "Unsupported source_type: #{@source_type}"
            end
            unless VALID_SPACING_MODES.include?(@spacing_mode)
              raise AssemblySpec::ValidationError, "Unsupported spacing_mode: #{@spacing_mode}"
            end
            if @source_type == 'definition' && @definition_name.strip.empty?
              raise AssemblySpec::ValidationError, 'definition_name is required when source_type is definition.'
            end

            coercion.validate_positive!(@width_mm, 'width_mm')
            coercion.validate_positive!(@depth_mm, 'depth_mm')
            coercion.validate_positive!(@height_mm, 'height_mm')
            coercion.validate_positive!(@spacing_mm, 'spacing_mm')
            coercion.validate_finite!(@lateral_offset_mm, 'lateral_offset_mm')
            coercion.validate_finite!(@vertical_offset_mm, 'vertical_offset_mm')
            coercion.validate_finite!(@rotation_deg, 'rotation_deg')
            self
          end

          def valid?
            validate!
            true
          rescue AssemblySpec::ValidationError
            false
          end

          def to_h
            {
              'member_name' => @member_name,
              'enabled' => @enabled,
              'source_type' => @source_type,
              'definition_name' => @definition_name,
              'width_mm' => @width_mm,
              'depth_mm' => @depth_mm,
              'height_mm' => @height_mm,
              'spacing_mm' => @spacing_mm,
              'spacing_mode' => @spacing_mode,
              'place_at_start' => @place_at_start,
              'place_at_end' => @place_at_end,
              'place_at_corners' => @place_at_corners,
              'upright_z' => @upright_z,
              'lateral_offset_mm' => @lateral_offset_mm,
              'vertical_offset_mm' => @vertical_offset_mm,
              'rotation_deg' => @rotation_deg,
              'material_name' => @material_name,
              'tag_name' => @tag_name
            }
          end
        end

        # One infill/span member placed between recurring component members.
        class SpanMemberSpec
          VALID_SPAN_TYPES = %w[panel picket_rail custom_profile].freeze

          DEFAULT_ATTRIBUTES = {
            member_name: 'Span',
            enabled: true,
            span_type: 'panel',
            source_component_member: '',
            profile_spec: nil,
            width_mm: 20.0,
            height_mm: 800.0,
            clear_gap_mm: 20.0,
            vertical_offset_mm: 100.0,
            lateral_offset_mm: 0.0,
            stepped_horizontal: false,
            material_name: '',
            tag_name: ''
          }.freeze

          attr_reader :member_name, :enabled, :span_type, :source_component_member,
                      :width_mm, :height_mm, :clear_gap_mm,
                      :vertical_offset_mm, :lateral_offset_mm, :stepped_horizontal,
                      :material_name, :tag_name

          def self.from_hash(raw_hash)
            hash = AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Span member')
            AssemblySpec::Coercion.reject_unknown_keys!(hash, DEFAULT_ATTRIBUTES.keys, 'span member')
            new(**DEFAULT_ATTRIBUTES.merge(hash))
          end

          def initialize(
            member_name: DEFAULT_ATTRIBUTES[:member_name],
            enabled: DEFAULT_ATTRIBUTES[:enabled],
            span_type: DEFAULT_ATTRIBUTES[:span_type],
            source_component_member: DEFAULT_ATTRIBUTES[:source_component_member],
            profile_spec: DEFAULT_ATTRIBUTES[:profile_spec],
            width_mm: DEFAULT_ATTRIBUTES[:width_mm],
            height_mm: DEFAULT_ATTRIBUTES[:height_mm],
            clear_gap_mm: DEFAULT_ATTRIBUTES[:clear_gap_mm],
            vertical_offset_mm: DEFAULT_ATTRIBUTES[:vertical_offset_mm],
            lateral_offset_mm: DEFAULT_ATTRIBUTES[:lateral_offset_mm],
            stepped_horizontal: DEFAULT_ATTRIBUTES[:stepped_horizontal],
            material_name: DEFAULT_ATTRIBUTES[:material_name],
            tag_name: DEFAULT_ATTRIBUTES[:tag_name]
          )
            coercion = AssemblySpec::Coercion
            @member_name = coercion.string_value(member_name, 'member_name')
            @enabled = coercion.boolean_value(enabled, 'enabled')
            @span_type = coercion.string_value(span_type, 'span_type')
            @source_component_member = coercion.string_value(source_component_member, 'source_component_member')
            @profile_spec = coercion.profile_spec_value(profile_spec, 'profile_spec', allow_nil: true)
            @width_mm = coercion.float_value(width_mm, 'width_mm')
            @height_mm = coercion.float_value(height_mm, 'height_mm')
            @clear_gap_mm = coercion.float_value(clear_gap_mm, 'clear_gap_mm')
            @vertical_offset_mm = coercion.float_value(vertical_offset_mm, 'vertical_offset_mm')
            @lateral_offset_mm = coercion.float_value(lateral_offset_mm, 'lateral_offset_mm')
            @stepped_horizontal = coercion.boolean_value(stepped_horizontal, 'stepped_horizontal')
            @material_name = coercion.string_value(material_name, 'material_name')
            @tag_name = coercion.string_value(tag_name, 'tag_name')
          end

          def profile_spec
            return nil if @profile_spec.nil?

            AssemblySpec::Coercion.copy_profile_spec(@profile_spec)
          end

          def validate!
            coercion = AssemblySpec::Coercion
            unless VALID_SPAN_TYPES.include?(@span_type)
              raise AssemblySpec::ValidationError, "Unsupported span_type: #{@span_type}"
            end
            if @span_type == 'custom_profile' && @profile_spec.nil?
              raise AssemblySpec::ValidationError, 'profile_spec is required when span_type is custom_profile.'
            end
            coercion.validate_profile_spec!(@profile_spec, 'profile_spec') unless @profile_spec.nil?

            coercion.validate_positive!(@width_mm, 'width_mm')
            coercion.validate_positive!(@height_mm, 'height_mm')
            coercion.validate_non_negative!(@clear_gap_mm, 'clear_gap_mm')
            coercion.validate_finite!(@vertical_offset_mm, 'vertical_offset_mm')
            coercion.validate_finite!(@lateral_offset_mm, 'lateral_offset_mm')
            self
          end

          def valid?
            validate!
            true
          rescue AssemblySpec::ValidationError
            false
          end

          def to_h
            {
              'member_name' => @member_name,
              'enabled' => @enabled,
              'span_type' => @span_type,
              'source_component_member' => @source_component_member,
              'profile_spec' => if @profile_spec.nil?
                                  nil
                                else
                                  AssemblySpec::Coercion.profile_spec_payload(@profile_spec)
                                end,
              'width_mm' => @width_mm,
              'height_mm' => @height_mm,
              'clear_gap_mm' => @clear_gap_mm,
              'vertical_offset_mm' => @vertical_offset_mm,
              'lateral_offset_mm' => @lateral_offset_mm,
              'stepped_horizontal' => @stepped_horizontal,
              'material_name' => @material_name,
              'tag_name' => @tag_name
            }
          end
        end

        # Multi-member parametric assembly specification with preset factories.
        class AssemblySpec
          VALID_PRESETS = %w[simple_railing fence_panel curb_guardrail].freeze

          DEFAULT_ATTRIBUTES = {
            assembly_name: 'Simple Railing',
            profile_members: [].freeze,
            component_members: [].freeze,
            span_members: [].freeze,
            material_name: '',
            tag_name: '',
            soften_angle_deg: 20.0
          }.freeze

          attr_reader :assembly_name, :material_name, :tag_name, :soften_angle_deg

          def self.from_hash(raw_hash)
            hash = AssemblySpec::Coercion.symbolize_hash(raw_hash, 'Assembly')
            AssemblySpec::Coercion.reject_unknown_keys!(hash, DEFAULT_ATTRIBUTES.keys, 'assembly')
            new(**DEFAULT_ATTRIBUTES.merge(hash))
          end

          def self.from_json(json_str)
            text = AssemblySpec::Coercion.json_text(json_str, 'Assembly JSON')
            parsed = JSON.parse(text)
            unless parsed.is_a?(Hash)
              raise AssemblySpec::ValidationError, 'Assembly JSON must be an object.'
            end

            from_hash(parsed)
          rescue JSON::ParserError, EncodingError => e
            raise AssemblySpec::ValidationError, "Invalid assembly JSON: #{e.message}"
          end

          def self.preset(name)
            key = name.to_s
            unless VALID_PRESETS.include?(key)
              raise AssemblySpec::ValidationError, "Unknown assembly preset: #{name}"
            end

            spec = send("build_preset_#{key}")
            spec.validate!
            spec
          end

          def self.build_preset_simple_railing
            new(
              assembly_name: 'Simple Railing',
              profile_members: [
                ProfileMemberSpec.new(
                  member_name: 'Top Rail',
                  profile_spec: ProfileSpec.new(
                    profile_name: 'Top Rail', preset: 'rect', width_mm: 60.0, height_mm: 40.0
                  ),
                  vertical_offset_mm: 1000.0
                )
              ],
              component_members: [
                ComponentMemberSpec.new(
                  member_name: 'Post',
                  source_type: 'parametric_box',
                  width_mm: 60.0,
                  depth_mm: 60.0,
                  height_mm: 1000.0,
                  spacing_mm: 1500.0
                )
              ],
              span_members: [
                SpanMemberSpec.new(
                  member_name: 'Glass/Infill Panel',
                  span_type: 'panel',
                  source_component_member: 'Post'
                )
              ]
            )
          end

          def self.build_preset_fence_panel
            new(
              assembly_name: 'Fence Panel',
              profile_members: [
                ProfileMemberSpec.new(
                  member_name: 'Bottom Rail',
                  profile_spec: ProfileSpec.new(
                    profile_name: 'Bottom Rail', preset: 'rect', width_mm: 100.0, height_mm: 40.0
                  )
                )
              ],
              component_members: [
                ComponentMemberSpec.new(
                  member_name: 'Post',
                  source_type: 'parametric_box',
                  width_mm: 90.0,
                  depth_mm: 90.0,
                  height_mm: 1800.0
                )
              ],
              span_members: [
                SpanMemberSpec.new(
                  member_name: 'Fence Panel',
                  span_type: 'panel',
                  source_component_member: 'Post'
                )
              ]
            )
          end

          def self.build_preset_curb_guardrail
            new(
              assembly_name: 'Curb Guardrail',
              profile_members: [
                ProfileMemberSpec.new(
                  member_name: 'Concrete Curb',
                  profile_spec: ProfileSpec.new(
                    profile_name: 'Concrete Curb', preset: 'rect', width_mm: 200.0, height_mm: 150.0
                  )
                ),
                ProfileMemberSpec.new(
                  member_name: 'Top Guardrail',
                  profile_spec: ProfileSpec.new(
                    profile_name: 'Top Guardrail', preset: 'rect', width_mm: 80.0, height_mm: 50.0
                  ),
                  vertical_offset_mm: 900.0
                )
              ],
              component_members: [
                ComponentMemberSpec.new(
                  member_name: 'Steel Post',
                  source_type: 'parametric_cylinder',
                  width_mm: 60.0,
                  depth_mm: 60.0,
                  height_mm: 900.0
                )
              ]
            )
          end

          class << self
            private :build_preset_simple_railing, :build_preset_fence_panel,
                    :build_preset_curb_guardrail
          end

          def initialize(
            assembly_name: DEFAULT_ATTRIBUTES[:assembly_name],
            profile_members: DEFAULT_ATTRIBUTES[:profile_members],
            component_members: DEFAULT_ATTRIBUTES[:component_members],
            span_members: DEFAULT_ATTRIBUTES[:span_members],
            material_name: DEFAULT_ATTRIBUTES[:material_name],
            tag_name: DEFAULT_ATTRIBUTES[:tag_name],
            soften_angle_deg: DEFAULT_ATTRIBUTES[:soften_angle_deg]
          )
            coercion = AssemblySpec::Coercion
            @assembly_name = coercion.string_value(assembly_name, 'assembly_name')
            @profile_members = normalize_members(profile_members, ProfileMemberSpec, 'profile_members')
            @component_members = normalize_members(component_members, ComponentMemberSpec, 'component_members')
            @span_members = normalize_members(span_members, SpanMemberSpec, 'span_members')
            @material_name = coercion.string_value(material_name, 'material_name')
            @tag_name = coercion.string_value(tag_name, 'tag_name')
            @soften_angle_deg = coercion.float_value(soften_angle_deg, 'soften_angle_deg')
          end

          def profile_members
            @profile_members.dup
          end

          def component_members
            @component_members.dup
          end

          def span_members
            @span_members.dup
          end

          def all_members_empty?
            enabled_members.empty?
          end

          def validate!
            coercion = AssemblySpec::Coercion
            coercion.validate_finite!(@soften_angle_deg, 'soften_angle_deg')
            if @soften_angle_deg.negative? || @soften_angle_deg > 180.0
              raise AssemblySpec::ValidationError, 'soften_angle_deg must be >= 0 and <= 180.'
            end

            validate_all_members!
            if all_members_empty?
              raise AssemblySpec::ValidationError, 'Assembly must contain at least one enabled member.'
            end

            validate_member_references!
            self
          end

          def valid?
            validate!
            true
          rescue AssemblySpec::ValidationError
            false
          end

          def to_h
            {
              'assembly_name' => @assembly_name,
              'profile_members' => @profile_members.map(&:to_h),
              'component_members' => @component_members.map(&:to_h),
              'span_members' => @span_members.map(&:to_h),
              'material_name' => @material_name,
              'tag_name' => @tag_name,
              'soften_angle_deg' => @soften_angle_deg
            }
          end

          def to_json(*args)
            JSON.generate(to_h, *args)
          end

          private

          def normalize_members(entries, expected_class, field)
            unless entries.is_a?(Array)
              raise AssemblySpec::ValidationError, "#{field} must be an Array."
            end

            entries.map do |entry|
              case entry
              when expected_class
                entry
              when Hash
                expected_class.from_hash(entry)
              else
                raise AssemblySpec::ValidationError,
                      "#{field} entries must be #{expected_class}."
              end
            end.freeze
          end

          def enabled_members
            @profile_members.select(&:enabled) +
              @component_members.select(&:enabled) +
              @span_members.select(&:enabled)
          end

          def validate_all_members!
            @profile_members.each(&:validate!)
            @component_members.each(&:validate!)
            @span_members.each(&:validate!)
          end

          def validate_member_references!
            component_names = @component_members.map(&:member_name)
            duplicates = component_names.tally.select { |_name, count| count > 1 }.keys
            unless duplicates.empty?
              raise AssemblySpec::ValidationError,
                    "Duplicate component member name(s): #{duplicates.join(', ')}"
            end

            components_by_name = @component_members.each_with_object({}) do |member, index|
              index[member.member_name] = member
            end
            @span_members.each do |span|
              source = span.source_component_member
              next if source.empty?

              target = components_by_name[source]
              if target.nil?
                raise AssemblySpec::ValidationError,
                      "Span member '#{span.member_name}' references unknown component member '#{source}'."
              end
              next unless span.enabled && !target.enabled

              raise AssemblySpec::ValidationError,
                    "Enabled span member '#{span.member_name}' references disabled component member '#{source}'."
            end
          end
        end
      end
    end
  end
end
