# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      module Geometry
        Sketchup.require 'dev_profile_assembly/core/geometry/miter_sweep' unless defined?(GeometryError)
        Sketchup.require 'dev_profile_assembly/core/schema/profile_spec' unless defined?(Schema::ProfileSpec)

        class FaceExtractionError < GeometryError; end

        # Read the outer boundary in a world-up frame without modifying the model.
        module FaceProfileExtractor
          SELECTION_ERROR = 'Select exactly one valid face.'
          # Allow for subtraction roundoff at the inclusive 0.001 inch boundary.
          DISTANCE_MM = 0.0254 + 1.0e-9
          MIN_AREA_MM2 = 0.001 * 25.4**2 # 0.001 square inch
          MIN_DETERMINANT = 1.0e-9
          private_constant :SELECTION_ERROR, :DISTANCE_MM, :MIN_AREA_MM2, :MIN_DETERMINANT

          class << self
            def extract_from_selection(selection)
              raise FaceExtractionError, SELECTION_ERROR unless selection.respond_to?(:each)

              face = nil
              selection.each do |entity|
                next unless valid_face?(entity)
                raise FaceExtractionError, SELECTION_ERROR if face

                face = entity
              end
              raise FaceExtractionError, SELECTION_ERROR unless face

              extract(face)
            end

            def extract(face, transformation: nil)
              raise FaceExtractionError, 'Expected a valid face.' unless valid_face?(face)
              raise FaceExtractionError, 'Faces with holes are not supported.' if face.loops.size > 1

              validate_transform!(transformation) unless transformation.nil?
              positions = face.outer_loop.vertices.map do |vertex|
                point = vertex.position
                point = point.transform(transformation) if transformation
                raise FaceExtractionError, 'Invalid face coordinates.' unless finite_xyz?(point)

                point
              end
              raise FaceExtractionError, 'Too few face vertices.' if positions.size < 3

              offsets = positions.map { |point| point - positions.first }
              u_axis, v_axis = profile_axes(loop_normal(offsets))
              projected = offsets.map { |v| [v.dot(u_axis).to_mm, v.dot(v_axis).to_mm] }
              build_profile(clean_boundary(projected))
            rescue Schema::ProfileSpec::ValidationError, ArgumentError, TypeError, RangeError => e
              raise FaceExtractionError, e.message
            end

            private

            def valid_face?(entity)
              entity.is_a?(Sketchup::Face) && entity.valid?
            end

            def finite_xyz?(value)
              [value.x, value.y, value.z].all? { |coord| coord.to_f.finite? }
            end

            def validate_transform!(transform)
              unless transform.is_a?(Geom::Transformation)
                raise FaceExtractionError, 'Expected a Geom::Transformation.'
              end

              # Use the full linear part, including any homogeneous scale.
              matrix = transform.to_a
              unless matrix.all?(&:finite?) && !matrix[15].zero?
                raise FaceExtractionError, 'Invalid transformation matrix.'
              end

              x, y, z = [0, 4, 8].map do |i|
                Geom::Vector3d.new(*matrix.slice(i, 3).map { |value| value.fdiv(matrix[15]) })
              end
              unless [x, y, z].all? { |axis| finite_xyz?(axis) && axis.valid? }
                raise FaceExtractionError, 'Invalid transformation axis.'
              end

              determinant = x.cross(y).dot(z).to_f
              unless determinant.finite? && determinant.abs > MIN_DETERMINANT
                raise FaceExtractionError, 'Singular face transformation.'
              end
            end

            # Signed triangle areas preserve winding through mirrors and shear.
            # The first point is the origin, so the closing cross product is zero.
            def loop_normal(offsets)
              area_vector = Geom::Vector3d.new(0, 0, 0)
              offsets.each_cons(2) do |a, b|
                area_vector += a.cross(b) if a.valid? && b.valid?
              end
              unit(area_vector)
            end

            def unit(vector)
              raise FaceExtractionError, 'Degenerate face basis.' unless finite_xyz?(vector) && vector.valid?

              vector.normalize
            end

            def profile_axes(normal)
              return [X_AXIS, Y_AXIS] if normal.parallel?(Z_AXIS)

              # n x (Z x n) is the projection of world Z onto the face.
              u_axis = unit(Z_AXIS.cross(normal))
              [u_axis, unit(normal.cross(u_axis))]
            end

            def close_points?(a, b)
              Math.hypot(a[0] - b[0], a[1] - b[1]) <= DISTANCE_MM
            end

            def clean_boundary(projected)
              points = []
              projected.each do |point|
                raise FaceExtractionError, 'Non-finite face projection.' unless point.all?(&:finite?)

                points << point if points.empty? || !close_points?(points.last, point)
              end
              points.pop while points.size > 1 && close_points?(points.last, points.first)
              raise FaceExtractionError, 'Too few distinct face vertices.' if points.uniq.size < 3

              points
            end

            def checked_signed_area(points)
              area = points.each_index.sum do |i|
                x, y = points[i - 1]
                u, v = points[i]
                x * v - y * u
              end * 0.5
              unless area.finite? && area.abs > MIN_AREA_MM2
                raise FaceExtractionError, 'Face area is too small.'
              end

              area
            end

            def build_profile(points)
              min_u, max_u = points.map(&:first).minmax
              min_v, max_v = points.map(&:last).minmax
              if max_u - min_u <= DISTANCE_MM || max_v - min_v <= DISTANCE_MM
                raise FaceExtractionError, 'Face dimensions are too small.'
              end

              checked_signed_area(points)
              rounded = points.map { |u, v| [(u - min_u).round(3), (v - min_v).round(3)] }
              rounded.reverse! if checked_signed_area(rounded).negative?
              profile = { points_mm: rounded, width_mm: (max_u - min_u).round(3), height_mm: (max_v - min_v).round(3) }
              Schema::ProfileSpec.new(preset: 'custom', **profile).validate!
              profile.merge(vertex_count: rounded.size.to_f)
            end
          end
        end
      end
    end
  end
end
