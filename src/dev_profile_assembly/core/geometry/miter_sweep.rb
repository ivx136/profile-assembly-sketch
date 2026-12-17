# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      module Geometry
        class GeometryError < StandardError; end

        # Shared by the sweep and the sampler so vertical runs inherit the same right axis.
        module PathGeometry
          CELL_OFFSETS = [-1, 0, 1].repeated_permutation(3).to_a.freeze
          Frame = Struct.new(:index, :start_point, :end_point, :distance_in, :length_in, :tangent, :right, :up) do
            def end_distance_in
              distance_in + length_in
            end

            def point_at(local_in)
              return start_point if local_in <= 0.0
              return end_point if local_in >= length_in

              start_point.offset(tangent, local_in)
            end
          end
          private_constant :Frame, :CELL_OFFSETS

          private

          def validate_path!(path)
            unless path.is_a?(PathData) && [true, false].include?(path.closed) && path.points.is_a?(Array)
              raise GeometryError, 'Expected PathData with points and a closed flag.'
            end

            points = path.points
            raise GeometryError, 'Too few path points.' if points.size < (path.closed ? 3 : 2)
            count = path.closed ? points.size : points.size - 1
            unless path.segment_count.is_a?(Integer) && path.segment_count == count
              raise GeometryError, 'Path segment count does not match its points.'
            end
            unless points.all? { |point| finite_point?(point) }
              raise GeometryError, 'Path requires finite Point3d coordinates.'
            end
          end

          def finite_point?(point)
            point.is_a?(Geom::Point3d) && [point.x, point.y, point.z].all? { |v| v.to_f.finite? }
          end

          # Check neighboring cells too, including positions on opposite sides of a cell boundary.
          def register_position(cells, coords, tolerance)
            x, y, z = coords.map { |value| (value / tolerance).floor }
            CELL_OFFSETS.each do |dx, dy, dz|
              nearby = cells[[x + dx, y + dy, z + dz]]
              next unless nearby

              nearby.each do |p|
                distance_sq = (p[0] - coords[0])**2 + (p[1] - coords[1])**2 + (p[2] - coords[2])**2
                return false if distance_sq <= tolerance * tolerance
              end
            end
            (cells[[x, y, z]] ||= []) << coords
            true
          end

          def stored_coordinates(point, v2: false)
            [point.x, point.y, point.z].map do |value|
              mm = value.to_mm.round(6)
              v2 ? (mm.to_r * Schema::AttributeStore::V2_COORD_SCALE).round : mm
            end
          end

          # AttributeStore rejects repeated vertices, including non-neighbors.
          def validate_spacing!(points, v2: false)
            tolerance = v2 ? Schema::AttributeStore::V2_SEGMENT_TOL_UM : Schema::AttributeStore::SEGMENT_TOL_MM
            cells = {}
            points.each do |point|
              unless register_position(cells, stored_coordinates(point, v2: v2), tolerance)
                raise GeometryError, 'Path vertices are too close to store distinctly.'
              end
            end
          end

          def unit(vector)
            raise GeometryError, 'Degenerate sweep direction.' unless vector.valid?

            vector.normalize
          end

          def unit_cross(a, b)
            raise GeometryError, 'Invalid cross product operands.' unless a.valid? && b.valid?

            unit(a.cross(b))
          end

          def segment_lengths(path)
            validate_path!(path)
            Array.new(path.segment_count) do |i|
              a = path.points[i]
              b = path.points[(i + 1) % path.points.size]
              raise GeometryError, 'Zero-length path segment.' if a == b

              length = a.distance(b).to_f
              raise GeometryError, 'Invalid path segment length.' unless length.finite? && length.positive?

              length
            end
          end

          def segment_frames(path)
            previous_right = nil
            distance = 0.0
            segment_lengths(path).map.with_index do |length, i|
              a = path.points[i]
              b = path.points[(i + 1) % path.points.size]
              tangent = unit(b - a)
              if tangent.parallel?(Z_AXIS)
                base = previous_right
                base = X_AXIS unless base&.valid? && !base.parallel?(tangent)
                up = unit_cross(base, tangent)
                right = unit_cross(tangent, up)
              else
                right = unit_cross(tangent, Z_AXIS)
                up = unit_cross(right, tangent)
              end
              previous_right = right
              frame = Frame.new(i, a, b, distance, length, tangent, right, up)
              distance += length
              frame
            end
          end
        end
        private_constant :PathGeometry

        # Sweep a CCW profile in segment-local Z-up frames. All positions are in inches.
        module MiterSweep
          extend PathGeometry

          MIN_INCIDENCE = 1.0e-6
          PLANAR_TOLERANCE_IN = 0.001
          Side = Struct.new(:corners, :outward, :split)
          Mesh = Struct.new(:sides, :caps, :boundary_size)
          private_constant :Side, :Mesh

          class << self
            def build(model, path_data, profile_spec)
              validate_model!(model)
              started = false
              result = build_into(model.active_entities, model, path_data, profile_spec, save_metadata: true) do
                started = model.start_operation('Profile Assembly: Build', true)
                raise GeometryError, 'Could not start build operation.' unless started
              end
              raise GeometryError, 'Could not commit build operation.' unless model.commit_operation

              result
            rescue StandardError
              model.abort_operation if started
              raise
            end

            # The caller owns the transaction. M1 opens it only after the mesh passes preflight.
            def build_into(target_entities, model, path_data, profile_spec, save_metadata: false, group_name: nil)
              raise GeometryError, 'Expected Sketchup::Entities.' unless target_entities.is_a?(Sketchup::Entities)
              validate_model!(model)
              raise GeometryError, 'Expected a ProfileSpec.' unless profile_spec.is_a?(Schema::ProfileSpec)

              profile_spec.validate!
              profile = profile_spec.to_local_points_in
              raise GeometryError, 'Profile needs at least three points.' if profile.size < 3

              mesh = prepare_mesh(path_data, profile, profile_spec.cap_ends)
              yield if block_given?

              group = target_entities.add_group
              entities = group.entities
              mesh.sides.each { |side| add_side(entities, side) }
              mesh.caps.each { |ring, normal| add_face(entities, ring, normal) }
              edges = entities.grep(Sketchup::Edge)
              finish_edges(edges, profile_spec.soften_angle_deg.degrees, mesh.boundary_size)
              apply_properties(group, model, profile_spec, group_name)
              if save_metadata == true
                Schema::AttributeStore.save(group, profile_spec, path_data.points, closed: path_data.closed)
              end
              { group: group, face_count: entities.grep(Sketchup::Face).size,
                edge_count: edges.size, closed: path_data.closed }
            end

            private

            def validate_model!(model)
              raise GeometryError, 'Expected a Sketchup::Model.' unless model.is_a?(Sketchup::Model)
            end

            def prepare_mesh(path, profile, cap_ends)
              frames = segment_frames(path)
              planes = miter_planes(path, frames)
              validate_spacing!(path.points)
              rings = project_rings(planes, frames, profile)
              sides = prepare_sides(frames, rings, profile)
              caps = []
              if !path.closed && cap_ends
                caps = [[rings.first, frames.first.tangent.reverse], [rings.last, frames.last.tangent]]
              end
              boundary_size = (path.closed || cap_ends) ? 0 : 2 * profile.size
              Mesh.new(sides, caps, boundary_size)
            end

            def miter_normal(incoming, outgoing)
              return incoming if incoming.samedirection?(outgoing)
              raise GeometryError, '180-degree reversal in path is not supported.' if incoming.parallel?(outgoing)

              normal = unit(incoming + outgoing)
              if incoming.dot(normal).abs <= MIN_INCIDENCE || outgoing.dot(normal).abs <= MIN_INCIDENCE
                raise GeometryError, 'Path is nearly parallel to its miter plane.'
              end
              normal
            end

            def miter_planes(path, frames)
              path.points.map.with_index do |point, i|
                next [point, frames.first.tangent] if !path.closed && i.zero?
                next [point, frames.last.tangent] if !path.closed && i == frames.size

                [point, miter_normal(frames[i - 1].tangent, frames[i].tangent)]
              end
            end

            def project_rings(planes, frames, profile)
              starts = []
              ends = []
              frames.each_with_index do |frame, i|
                following = (i + 1) % planes.size
                origin = planes[i].first
                starts[i] = []
                ends[following] = []
                profile.each do |x, y|
                  base = origin.offset(frame.right, x).offset(frame.up, y)
                  line = [base, frame.tangent]
                  starts[i] << intersect(line, planes[i])
                  ends[following] << intersect(line, planes[following])
                end
              end

              planes.each_index.map do |i|
                next starts[i] unless ends[i]
                next ends[i] unless starts[i]

                shared_ring(planes[i], frames[i - 1].right, frames[i].right, ends[i], starts[i])
              end
            end

            def intersect(line, plane)
              point = Geom.intersect_line_plane(line, plane)
              raise GeometryError, 'Cannot project profile onto miter plane.' unless finite_point?(point)

              point
            end

            # A compound bend can project two different Z-up sections onto the same plane.
            # Reflect the incoming right axis across the miter to measure their relative roll.
            # The sum of the projections scales by 2*cos(roll/2). Remove that scale so both
            # segments share one seam without shrinking the profile or its anchor offset.
            def shared_ring(plane, incoming, outgoing, before, after)
              return before if before == after

              origin, normal = plane
              cos_roll = incoming.dot(outgoing) - 2.0 * incoming.dot(normal) * outgoing.dot(normal)
              scale_sq = 2.0 + 2.0 * cos_roll
              raise GeometryError, 'Opposing profile frames at miter.' if scale_sq <= 1.0e-12

              weight = 1.0 / Math.sqrt(scale_sq)
              before.zip(after).map do |a, b|
                origin + Geom::Vector3d.linear_combination(weight, a - origin, weight, b - origin)
              end
            end

            def prepare_sides(frames, rings, profile)
              sides = []
              frames.each_with_index do |frame, i|
                first = rings[i]
                last = rings[(i + 1) % rings.size]
                profile.each_index do |j|
                  k = (j + 1) % profile.size
                  dx = profile[k][0] - profile[j][0]
                  dy = profile[k][1] - profile[j][1]
                  outward = Geom::Vector3d.linear_combination(dy, frame.right, -dx, frame.up)
                  corners = [first[j], first[k], last[k], last[j]]
                  sides << Side.new(corners, outward, split_quad?(corners, outward))
                end
              end
              sides
            end

            def split_quad?(corners, outward)
              if corners.combination(2).any? { |a, b| a == b }
                raise GeometryError, 'Coincident sweep corners. Check profile size and path length.'
              end

              a0, a1, b1, b0 = corners
              normal = unit_cross(a1 - a0, b1 - a0)
              other = unit_cross(b1 - a0, b0 - a0)
              # With right x up = -tangent, both triangles initially wind inward.
              # Reversing just one would hide a fold where adjacent miters overlap.
              unless outward.valid? && normal.dot(outward).negative? && other.dot(outward).negative?
                raise GeometryError, 'Folded sweep face. Check profile size and path length.'
              end
              (b0 - a0).dot(normal).abs > PLANAR_TOLERANCE_IN
            end

            def apply_properties(group, model, spec, group_name)
              group.name = group_name || "Profile Assembly: #{spec.profile_name}"
              unless spec.material_name.empty?
                material = model.materials[spec.material_name]
                group.material = material if material
              end
              group.layer = model.layers.add(spec.tag_name) unless spec.tag_name.empty?
            end

            def add_side(entities, side)
              return add_face(entities, side.corners, side.outward) unless side.split

              a0, a1, b1, b0 = side.corners
              first = add_face(entities, [a0, a1, b1], side.outward)
              second = add_face(entities, [a0, b1, b0], side.outward)
              diagonal = (first.edges & second.edges).first
              raise GeometryError, 'Missing shared diagonal.' unless diagonal

              soften(diagonal)
            end

            def add_face(entities, points, outward)
              face = entities.add_face(points)
              raise GeometryError, 'Could not create sweep face.' unless face&.valid?

              face.reverse! if face.normal.dot(outward).negative?
              unless face.normal.dot(outward).positive?
                raise GeometryError, 'Could not orient sweep face outward.'
              end
              face
            end

            def finish_edges(edges, threshold, expected_boundary)
              boundary = 0
              edges.each do |edge|
                faces = edge.faces
                if faces.size == 1
                  boundary += 1
                  next
                end
                raise GeometryError, 'Non-manifold sweep edge.' unless faces.size == 2
                next if edge.soft?

                soften(edge) if faces.first.normal.angle_between(faces.last.normal) <= threshold
              end
              raise GeometryError, 'Unexpected opening in sweep.' unless boundary == expected_boundary
            end

            def soften(edge)
              edge.soft = true
              edge.smooth = true
            end
          end
        end
      end
    end
  end
end
