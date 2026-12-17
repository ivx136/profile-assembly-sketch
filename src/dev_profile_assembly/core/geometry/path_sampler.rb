# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      module Geometry
        Sketchup.require 'dev_profile_assembly/core/geometry/miter_sweep' unless defined?(PathGeometry)

        # Station and span distances are measured along the path, before component offsets.
        module PathSampler
          extend PathGeometry

          POSITION_TOLERANCE_IN = 0.001
          MIN_TRIMMED_LENGTH_IN = Schema::AttributeStore::SEGMENT_TOL_MM.mm.to_f
          # Subtracting setbacks or gaps loses precision relative to the uncut length.
          ROUNDING_MARGIN = 4 * Float::EPSILON
          private_constant :ROUNDING_MARGIN

          Station = Struct.new(:point, :tangent, :right, :up, :distance_in, :segment_index, :kind, :transform,
                               keyword_init: true)
          SpanInterval = Struct.new(:start_point, :end_point, :start_distance_in, :end_distance_in,
                                    :segment_index, :tangent, :right, :up, :length_in, keyword_init: true)

          class << self
            def total_length_in(path_data)
              segment_lengths(path_data).sum(0.0)
            end

            def trim_path(path_data, start_setback_mm: 0.0, end_setback_mm: 0.0)
              start_in = non_negative_inches(start_setback_mm, :start_setback_mm)
              end_in = non_negative_inches(end_setback_mm, :end_setback_mm)
              frames = segment_frames(path_data)
              return path_data if start_in <= POSITION_TOLERANCE_IN && end_in <= POSITION_TOLERANCE_IN
              raise GeometryError, 'Setbacks are not supported on closed loop paths.' if path_data.closed

              length = frames.last.end_distance_in
              finish_in = length - end_in
              if finish_in - start_in <= MIN_TRIMMED_LENGTH_IN + ROUNDING_MARGIN * length
                raise GeometryError, 'Remaining path length after setbacks is too short.'
              end

              first = point_at_distance(frames, start_in)
              last = point_at_distance(frames, finish_in)
              points = [first]
              frames.each do |frame|
                next unless frame.distance_in > start_in && frame.distance_in < finish_in

                corner = frame.start_point
                points << corner unless too_close?(points.last, corner)
              end
              # Only collapse adjacent corners. A return to a distant vertex must not cut across the path.
              points.pop while points.size > 1 && too_close?(points.last, last)
              points << last
              validate_spacing!(points, v2: true)
              PathData.new(points: points, closed: false, segment_count: points.size - 1)
            end

            def sample_stations(path_data, component_spec)
              unless component_spec.is_a?(Schema::ComponentMemberSpec)
                raise GeometryError, 'Expected a ComponentMemberSpec.'
              end
              component_spec.validate!
              frames = segment_frames(path_data)
              stations = []
              cells = {}
              frames.each do |frame|
                # Corners use the outgoing frame. A loop has one corner at the seam and no endpoints.
                first = !path_data.closed && frame.index.zero?
                last = !path_data.closed && frame.index == frames.size - 1
                place_start = first ? component_spec.place_at_start : component_spec.place_at_corners
                place_end = last ? component_spec.place_at_end : component_spec.place_at_corners
                if place_start
                  add_station(stations, cells, frame, 0.0, first ? :start : :corner, component_spec)
                end
                each_interior_distance(frame.length_in, component_spec, place_start, place_end) do |local_in|
                  add_station(stations, cells, frame, local_in, :intermediate, component_spec)
                end
              end
              if !path_data.closed && component_spec.place_at_end
                add_station(stations, cells, frames.last, frames.last.length_in, :end, component_spec)
              end
              stations
            end

            def sample_span_intervals(path_data, stations: nil, clear_gap_mm: 0.0)
              gap_in = non_negative_inches(clear_gap_mm, :clear_gap_mm)
              by_axis = station_index(stations)
              intervals = []
              segment_frames(path_data).each do |frame|
                segment_cuts(frame, by_axis).each_cons(2) do |left, right|
                  start_in = left + gap_in
                  finish_in = right - gap_in
                  next if finish_in - start_in <= position_tolerance(right)

                  intervals << SpanInterval.new(
                    start_point: frame.point_at(start_in), end_point: frame.point_at(finish_in),
                    start_distance_in: frame.distance_in + start_in, end_distance_in: frame.distance_in + finish_in,
                    segment_index: frame.index, tangent: frame.tangent, right: frame.right, up: frame.up,
                    length_in: finish_in - start_in
                  )
                end
              end
              intervals
            end

            private

            def non_negative_inches(value, field)
              unless value.is_a?(Numeric) && value.real? && value.to_f.finite? && value >= 0
                raise GeometryError, "#{field} must be a finite non-negative number."
              end

              value.to_f.mm.to_f
            end

            def point_at_distance(frames, distance_in)
              frame = frames.bsearch { |segment| segment.end_distance_in >= distance_in }
              frame.point_at(distance_in - frame.distance_in)
            end

            # A cut can leave a corner just above SketchUp's tolerance but indistinguishable
            # from the new endpoint after AttributeStore rounds its coordinates.
            def too_close?(a, b)
              return true if a.distance(b).to_f <= MIN_TRIMMED_LENGTH_IN

              coords = stored_coordinates(a, v2: true).zip(stored_coordinates(b, v2: true))
              distance_sq = coords.sum { |x, y| (x - y)**2 }
              distance_sq <= Schema::AttributeStore::V2_SEGMENT_TOL_UM_SQ
            end

            def position_tolerance(length)
              POSITION_TOLERANCE_IN + ROUNDING_MARGIN * length
            end

            def each_interior_distance(length, spec, place_start, place_end)
              return if spec.spacing_mode == 'corners_only'

              spacing = spec.spacing_mm.mm.to_f
              ratio = length / spacing
              raise GeometryError, 'Spacing is too small.' unless ratio.finite?

              # Avoid adding a whole subdivision when conversion rounds an exact multiple up.
              count = (ratio - ROUNDING_MARGIN * ratio).ceil
              return if count <= 1

              fixed = spec.spacing_mode == 'fixed_spacing'
              step = fixed ? spacing : length / count
              tolerance = position_tolerance(length)
              limit = (fixed || place_end) ? length - tolerance : length
              # Skip coincident candidates directly even when the requested spacing is tiny.
              stride = (tolerance / step).floor + 1
              first_index = place_start ? stride : 1
              first_index.step(count - 1, stride) do |index|
                local_in = index * step
                break if local_in >= limit

                yield local_in
              end
            end

            def add_station(stations, cells, frame, local_in, kind, spec)
              point = frame.point_at(local_in)
              coords = [point.x.to_f, point.y.to_f, point.z.to_f]
              return unless register_position(cells, coords, POSITION_TOLERANCE_IN)

              stations << Station.new(
                point: point, tangent: frame.tangent, right: frame.right, up: frame.up,
                distance_in: frame.distance_in + local_in, segment_index: frame.index, kind: kind,
                transform: station_transform(point, frame, spec)
              )
            end

            def station_transform(point, frame, spec)
              if spec.upright_z
                z_axis = Z_AXIS
                tangent = frame.tangent
                y_axis = if tangent.parallel?(z_axis)
                           unit_cross(z_axis, frame.right)
                         else
                           unit(Geom::Vector3d.new(tangent.x, tangent.y, 0.0))
                         end
                x_axis = unit_cross(y_axis, z_axis)
              else
                x_axis, y_axis, z_axis = frame.right, frame.tangent, frame.up
              end
              unless x_axis.valid? && y_axis.valid? && z_axis.valid? && x_axis.cross(y_axis).dot(z_axis).positive?
                raise GeometryError, 'Expected a right-handed station frame.'
              end

              origin = point.offset(x_axis, spec.lateral_offset_mm.mm.to_f)
                            .offset(z_axis, spec.vertical_offset_mm.mm.to_f)
              axes = Geom::Transformation.axes(origin, x_axis, y_axis, z_axis)
              return axes if spec.rotation_deg.zero?

              Geom::Transformation.rotation(origin, z_axis, spec.rotation_deg.degrees) * axes
            end

            def station_index(stations)
              return if stations.nil?
              unless stations.is_a?(Array) && stations.all? { |s| s.is_a?(Station) && finite_point?(s.point) }
                raise GeometryError, 'Expected stations with finite Point3d positions.'
              end
              return if stations.empty?

              points = stations.map(&:point)
              Hash.new do |index, axis|
                index[axis] = points.sort_by { |point| point.public_send(axis).to_f }
              end
            end

            # Restrict projection to the segment's range on its dominant axis. Each axis is sorted once.
            def segment_candidates(frame, by_axis, tolerance)
              axis = %i[x y z].max_by { |key| frame.tangent.public_send(key).abs }
              points = by_axis[axis]
              low, high = [frame.start_point.public_send(axis).to_f, frame.end_point.public_send(axis).to_f].minmax
              first = points.bsearch_index { |point| point.public_send(axis).to_f >= low - tolerance }
              return [] unless first

              limit = points.bsearch_index { |point| point.public_send(axis).to_f > high + tolerance }
              points[first...limit]
            end

            # Use geometry rather than segment_index so stations from a trimmed path also work.
            def segment_cuts(frame, by_axis)
              return [0.0, frame.length_in] unless by_axis

              tolerance = position_tolerance(frame.length_in)
              distances = segment_candidates(frame, by_axis, tolerance).filter_map do |point|
                local_in = (point - frame.start_point).dot(frame.tangent)
                next unless local_in > tolerance && local_in < frame.length_in - tolerance

                local_in if point.distance(frame.point_at(local_in)).to_f <= tolerance
              end
              cuts = [0.0]
              distances.sort.each do |distance|
                cuts << distance if distance - cuts.last > tolerance
              end
              cuts << frame.length_in
            end
          end
        end
      end
    end
  end
end
