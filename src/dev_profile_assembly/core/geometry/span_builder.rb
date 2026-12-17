# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      module Geometry
        Sketchup.require 'dev_profile_assembly/core/schema/profile_spec' unless defined?(Schema::ProfileSpec)
        Sketchup.require 'dev_profile_assembly/core/schema/assembly_spec' unless defined?(Schema::SpanMemberSpec)
        Sketchup.require 'dev_profile_assembly/core/schema/attribute_store' unless defined?(Schema::AttributeStore)
        Sketchup.require 'dev_profile_assembly/core/geometry/path_extractor' unless defined?(PathData)
        Sketchup.require 'dev_profile_assembly/core/geometry/path_sampler' unless defined?(PathSampler)
        Sketchup.require 'dev_profile_assembly/core/geometry/miter_sweep' unless defined?(MiterSweep)

        # Intervals already include the clear gap. The caller owns the assembly operation.
        module SpanBuilder
          extend PathGeometry

          MIN_SPAN_LENGTH_IN = 0.001
          DEFAULT_PICKET_SPACING_IN = 120.0.mm.to_f
          PICKET_WIDTH_IN = 16.0.mm.to_f
          RAIL_HEIGHT_IN = 30.0.mm.to_f

          class << self
            def build_into(target_entities, model, intervals, span_spec, soften_angle_deg: 20.0,
                           assembly_material_name: '', assembly_tag_name: '', group_name: nil)
              validate_inputs!(target_entities, model, intervals, span_spec, soften_angle_deg)
              empty = { group: nil, span_count: 0, face_count: 0 }
              return empty if !span_spec.enabled || intervals.empty?

              profile = effective_profile(span_spec, soften_angle_deg) if span_spec.span_type == 'custom_profile'
              group = target_entities.add_group
              span_count = 0
              face_count = intervals.sum do |interval|
                faces = build_interval(group.entities, model, interval, span_spec, profile)
                span_count += 1 if faces.positive?
                faces
              end
              if span_count.zero?
                group.erase!
                return empty
              end

              group.name = group_name && !group_name.to_s.empty? ? group_name.to_s : "Span: #{span_spec.member_name}"
              apply_properties(group, model, span_spec, assembly_material_name, assembly_tag_name)
              { group: group, span_count: span_count, face_count: face_count }
            end

            private

            def validate_inputs!(entities, model, intervals, spec, angle)
              raise GeometryError, 'Expected Sketchup::Entities.' unless entities.is_a?(Sketchup::Entities)
              raise GeometryError, 'Expected a Sketchup::Model.' unless model.is_a?(Sketchup::Model)
              raise GeometryError, 'Expected a SpanMemberSpec.' unless spec.is_a?(Schema::SpanMemberSpec)

              spec.validate!
              unless intervals.is_a?(Array) && intervals.all? { |interval| valid_interval?(interval) }
                raise GeometryError, 'Expected SpanIntervals with finite endpoints and lengths.'
              end
              unless angle.is_a?(Numeric) && angle.real? && angle.to_f.finite? && angle >= 0
                raise GeometryError, 'soften_angle_deg must be a finite non-negative number.'
              end
            rescue Schema::AssemblySpec::ValidationError, Schema::ProfileSpec::ValidationError => e
              raise GeometryError, e.message
            end

            def valid_interval?(interval)
              interval.is_a?(PathSampler::SpanInterval) &&
                finite_point?(interval.start_point) && finite_point?(interval.end_point) &&
                interval.length_in.is_a?(Numeric) && interval.length_in.real? && interval.length_in.to_f.finite? &&
                valid_optional_right?(interval.right)
            end

            def valid_optional_right?(vector)
              return true if vector.nil?

              vector.is_a?(Geom::Vector3d) &&
                [vector.x, vector.y, vector.z].all? { |coord| coord.is_a?(Numeric) && coord.real? && coord.to_f.finite? } &&
                vector.length.to_f.finite?
            end

            def effective_profile(spec, angle)
              profile = spec.profile_spec
              raise GeometryError, 'Expected a ProfileSpec for custom_profile.' unless profile.is_a?(Schema::ProfileSpec)

              # MiterSweep reads its softening threshold from the profile itself.
              profile.validate!
              Schema::ProfileSpec.from_hash(profile.to_h.merge('soften_angle_deg' => angle)).validate!
            rescue Schema::ProfileSpec::ValidationError => e
              raise GeometryError, e.message
            end

            def apply_properties(group, model, spec, assembly_material, assembly_tag)
              name = spec.material_name.empty? ? assembly_material.to_s : spec.material_name
              material = model.materials[name] unless name.empty?
              group.material = material if material
              tag = spec.tag_name.empty? ? assembly_tag.to_s : spec.tag_name
              group.layer = model.layers.add(tag) unless tag.empty?
            end

            def build_interval(entities, model, interval, spec, profile)
              return 0 if interval.length_in <= MIN_SPAN_LENGTH_IN

              first, last = interval.start_point, interval.end_point
              horizontal = Geom::Vector3d.new(last.x - first.x, last.y - first.y, 0.0)
              run = horizontal.length.to_f
              return 0 if !profile && (!horizontal.valid? || run <= MIN_SPAN_LENGTH_IN)

              side = if horizontal.valid?
                       unit_cross(horizontal.normalize, Z_AXIS)
                     elsif interval.right.is_a?(Geom::Vector3d) && interval.right.valid?
                       interval.right.normalize
                     else
                       X_AXIS
                     end
              lateral = spec.lateral_offset_mm.mm.to_f
              vertical = spec.vertical_offset_mm.mm.to_f
              level = [first.z, last.z].min if spec.stepped_horizontal
              start_pt, end_pt = [first, last].map do |point|
                base = level ? Geom::Point3d.new(point.x, point.y, level) : point
                base.offset(side, lateral).offset(Z_AXIS, vertical)
              end
              return sweep_profile(entities, model, start_pt, end_pt, profile) if profile

              width = spec.width_mm.mm.to_f
              height = spec.height_mm.mm.to_f
              return 0 if width <= MIN_SPAN_LENGTH_IN || height <= MIN_SPAN_LENGTH_IN

              if spec.span_type == 'panel'
                add_prism(entities, start_pt, end_pt, side, width, height)
              else
                add_railing(entities, start_pt, end_pt, side, run, width, height)
              end
            end

            def sweep_profile(entities, model, first, last, profile)
              return 0 if first.distance(last).to_f <= Schema::AttributeStore::SEGMENT_TOL_MM.mm.to_f

              # Match PathSampler at the storage boundary even if subtracting large
              # coordinates rounded a 0.03 mm span just above the distance limit.
              pairs = stored_coordinates(first, v2: true).zip(stored_coordinates(last, v2: true))
              return 0 if pairs.sum { |a, b| (b - a)**2 } <= Schema::AttributeStore::V2_SEGMENT_TOL_UM_SQ

              path = PathData.new(points: [first, last], closed: false, segment_count: 1)
              MiterSweep.build_into(entities, model, path, profile, save_metadata: false).fetch(:face_count)
            end

            def add_railing(entities, first, last, side, run, width, height)
              rail_h = [RAIL_HEIGHT_IN, height * 0.25].min
              return 0 if rail_h <= MIN_SPAN_LENGTH_IN

              faces = add_prism(entities, first, last, side, width, rail_h)
              top = height - rail_h
              faces += add_prism(entities, first.offset(Z_AXIS, top), last.offset(Z_AXIS, top), side, width, rail_h)
              inner_h = height - 2.0 * rail_h
              picket_w = [PICKET_WIDTH_IN, width, run * 0.5].min
              return faces if inner_h <= MIN_SPAN_LENGTH_IN || picket_w <= MIN_SPAN_LENGTH_IN

              # Space centers in XY, then sample both ends of each picket on the inclined rail.
              count = [(run / DEFAULT_PICKET_SPACING_IN).round, 1].max
              margin = (run - (count - 1) * DEFAULT_PICKET_SPACING_IN - picket_w) * 0.5
              origin = first.offset(Z_AXIS, rail_h)
              tangent = unit(last - first)
              scale = first.distance(last).to_f / run
              count.times do |index|
                left = margin + index * DEFAULT_PICKET_SPACING_IN
                a = origin.offset(tangent, left * scale)
                b = origin.offset(tangent, (left + picket_w) * scale)
                faces += add_prism(entities, a, b, side, picket_w, inner_h)
              end
              faces
            end

            # Each solid has its own edge topology, even where a picket meets a rail.
            def add_prism(entities, first, last, side, width, height)
              half = width * 0.5
              bottom = [first.offset(side, half), last.offset(side, half),
                        last.offset(side, -half), first.offset(side, -half)]
              top = bottom.map { |point| point.offset(Z_AXIS, height) }
              solid = entities.add_group.entities
              add_face(solid, bottom.reverse, Z_AXIS.reverse)
              add_face(solid, top, Z_AXIS)
              bottom.each_index do |i|
                j = (i + 1) % bottom.size
                # The preceding edge points from the opposite side toward this face.
                add_face(solid, [bottom[i], bottom[j], top[j], top[i]], bottom[i] - bottom[i - 1])
              end
              6
            end

            def add_face(entities, corners, outward)
              face = entities.add_face(corners)
              raise GeometryError, 'Could not create span face.' unless face&.valid?

              face.reverse! if face.normal.dot(outward).negative?
              raise GeometryError, 'Could not orient span face outward.' unless face.normal.dot(outward).positive?
            end
          end
        end
      end
    end
  end
end
