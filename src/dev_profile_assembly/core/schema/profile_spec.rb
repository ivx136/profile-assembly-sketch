# frozen_string_literal: true

require 'json'

module DevName
  module ProfileAssembly
    module Core
      module Schema
        # Parametric 2D profile specification stored in millimeters and
        # transformed into SketchUp internal inches with CCW winding.
        class ProfileSpec
          class ValidationError < StandardError; end

          VALID_PRESETS = %w[rect l_angle c_channel baseboard custom].freeze
          VALID_ANCHORS = %w[
            bottom_center
            bottom_left
            bottom_right
            center
            top_center
            top_left
            top_right
            origin
          ].freeze

          DEFAULT_ATTRIBUTES = {
            profile_name: 'Rect 100x200',
            preset: 'rect',
            width_mm: 100.0,
            height_mm: 200.0,
            thickness_mm: 10.0,
            points_mm: nil,
            anchor: 'bottom_center',
            offset_x_mm: 0.0,
            offset_y_mm: 0.0,
            rotation_deg: 0.0,
            mirror_x: false,
            material_name: '',
            tag_name: '',
            soften_angle_deg: 20.0,
            cap_ends: true
          }.freeze

          EDGE_TOL_MM = 0.03
          EDGE_TOL_MM_SQ = EDGE_TOL_MM * EDGE_TOL_MM
          AREA_TOL_MM_SQ = 1.0e-3
          INTERSECT_EPS = 1.0e-9

          attr_reader :profile_name, :preset, :width_mm, :height_mm,
                      :thickness_mm, :anchor, :offset_x_mm,
                      :offset_y_mm, :rotation_deg, :mirror_x,
                      :material_name, :tag_name, :soften_angle_deg,
                      :cap_ends

          def self.from_hash(raw_hash)
            raise ValidationError, 'Profile attributes must be a Hash.' unless raw_hash.is_a?(Hash)

            hash = symbolize_keys(raw_hash)
            unknown_keys = hash.keys - DEFAULT_ATTRIBUTES.keys
            unless unknown_keys.empty?
              raise ValidationError, "Unknown profile attribute(s): #{unknown_keys.join(', ')}"
            end

            new(**DEFAULT_ATTRIBUTES.merge(hash))
          end

          def self.from_json(json_str)
            parsed = JSON.parse(json_str.to_s)
            raise ValidationError, 'Profile JSON must be an object.' unless parsed.is_a?(Hash)

            from_hash(parsed)
          rescue JSON::ParserError => e
            raise ValidationError, "Invalid profile JSON: #{e.message}"
          end

          def self.symbolize_keys(hash)
            hash.each_with_object({}) do |(key, value), result|
              unless key.is_a?(String) || key.is_a?(Symbol)
                raise ValidationError, "Profile attribute keys must be strings or symbols: #{key.inspect}"
              end

              result[key.to_sym] = value
            end
          end
          private_class_method :symbolize_keys

          def initialize(
            profile_name: DEFAULT_ATTRIBUTES[:profile_name],
            preset: DEFAULT_ATTRIBUTES[:preset],
            width_mm: DEFAULT_ATTRIBUTES[:width_mm],
            height_mm: DEFAULT_ATTRIBUTES[:height_mm],
            thickness_mm: DEFAULT_ATTRIBUTES[:thickness_mm],
            points_mm: nil,
            anchor: DEFAULT_ATTRIBUTES[:anchor],
            offset_x_mm: DEFAULT_ATTRIBUTES[:offset_x_mm],
            offset_y_mm: DEFAULT_ATTRIBUTES[:offset_y_mm],
            rotation_deg: DEFAULT_ATTRIBUTES[:rotation_deg],
            mirror_x: DEFAULT_ATTRIBUTES[:mirror_x],
            material_name: DEFAULT_ATTRIBUTES[:material_name],
            tag_name: DEFAULT_ATTRIBUTES[:tag_name],
            soften_angle_deg: DEFAULT_ATTRIBUTES[:soften_angle_deg],
            cap_ends: DEFAULT_ATTRIBUTES[:cap_ends]
          )
            raw_name = profile_name.to_s.strip
            @profile_name = raw_name.empty? ? DEFAULT_ATTRIBUTES[:profile_name] : raw_name
            @preset = preset.to_s
            @width_mm = Float(width_mm)
            @height_mm = Float(height_mm)
            @thickness_mm = Float(thickness_mm)
            @anchor = anchor.to_s
            @offset_x_mm = Float(offset_x_mm)
            @offset_y_mm = Float(offset_y_mm)
            @rotation_deg = Float(rotation_deg)
            @mirror_x = parse_boolean(mirror_x, default: false, field: 'mirror_x')
            @material_name = material_name.to_s
            @tag_name = tag_name.to_s
            @soften_angle_deg = Float(soften_angle_deg)
            @cap_ends = parse_boolean(cap_ends, default: true, field: 'cap_ends')
            @custom_points_mm = normalize_points(points_mm)
          rescue ArgumentError, TypeError => e
            raise ValidationError, "Invalid numeric parameter: #{e.message}"
          end

          def points_mm
            resolved_points_mm
          end

          def valid?
            validate!
            true
          rescue ValidationError
            false
          end

          def validate!
            validate_strings!
            validate_booleans!
            validate_numbers!
            validate_polygon!(resolved_points_mm)
            self
          end

          def resolved_points_mm
            return @custom_points_mm.map(&:dup) if @preset == 'custom' && @custom_points_mm

            generate_preset_points_mm
          end

          # Transforms 2D mm profile points into SketchUp local inch coordinates
          # guaranteed to have finite coordinates and counter-clockwise (CCW) winding.
          def to_local_points_in
            validate!
            pts_mm = apply_anchor(resolved_points_mm)
            pts_mm = apply_mirror(pts_mm)
            pts_mm = apply_rotation(pts_mm)
            pts_mm = ensure_ccw(pts_mm)
            pts_mm = apply_offset(pts_mm)
            pts_in = pts_mm.map { |x_mm, y_mm| [x_mm.mm.to_f, y_mm.mm.to_f] }
            validate_transformed_points!(pts_in)
            pts_in
          end

          def to_h
            {
              'profile_name' => @profile_name,
              'preset' => @preset,
              'width_mm' => @width_mm,
              'height_mm' => @height_mm,
              'thickness_mm' => @thickness_mm,
              'points_mm' => resolved_points_mm,
              'anchor' => @anchor,
              'offset_x_mm' => @offset_x_mm,
              'offset_y_mm' => @offset_y_mm,
              'rotation_deg' => @rotation_deg,
              'mirror_x' => @mirror_x,
              'material_name' => @material_name,
              'tag_name' => @tag_name,
              'soften_angle_deg' => @soften_angle_deg,
              'cap_ends' => @cap_ends
            }
          end

          def to_json(*args)
            JSON.generate(to_h, *args)
          end

          private

          def parse_boolean(value, default:, field:)
            return default if value.nil?
            return true if value == true || value == 'true'
            return false if value == false || value == 'false'

            raise ValidationError, "#{field} must be a boolean."
          end

          def normalize_points(raw_points)
            return nil unless @preset == 'custom'
            return [] unless raw_points.is_a?(Array)

            raw_points.map do |pt|
              unless pt.is_a?(Array) && pt.size == 2 && !pt[0].nil? && !pt[1].nil?
                raise ValidationError, 'Each custom point must be a [x_mm, y_mm] pair.'
              end

              [Float(pt[0]), Float(pt[1])]
            end
          end

          def generate_preset_points_mm
            w = @width_mm
            h = @height_mm
            case @preset
            when 'rect'
              [[0.0, 0.0], [w, 0.0], [w, h], [0.0, h]]
            when 'l_angle'
              t = [@thickness_mm, w * 0.49, h * 0.49].min
              [[0.0, 0.0], [w, 0.0], [w, t], [t, t], [t, h], [0.0, h]]
            when 'c_channel'
              t = [@thickness_mm, w * 0.45, h * 0.45].min
              [
                [0.0, 0.0], [w, 0.0], [w, t], [t, t],
                [t, h - t], [w, h - t], [w, h], [0.0, h]
              ]
            when 'baseboard'
              t = [@thickness_mm, w * 0.6].min
              s = [t * 1.5, h * 0.4].min
              [[0.0, 0.0], [w, 0.0], [w, h - s], [t, h], [0.0, h]]
            else
              []
            end
          end

          def validate_strings!
            raise ValidationError, "Unsupported preset: #{@preset}" unless VALID_PRESETS.include?(@preset)
            raise ValidationError, "Unsupported anchor: #{@anchor}" unless VALID_ANCHORS.include?(@anchor)
          end

          def validate_booleans!
            unless [true, false].include?(@mirror_x)
              raise ValidationError, 'mirror_x must be a boolean.'
            end
            return if [true, false].include?(@cap_ends)

            raise ValidationError, 'cap_ends must be a boolean.'
          end

          def validate_numbers!
            numeric_fields = [
              @width_mm, @height_mm, @thickness_mm,
              @offset_x_mm, @offset_y_mm, @rotation_deg, @soften_angle_deg
            ]
            unless numeric_fields.all? { |val| val.is_a?(Numeric) && val.finite? }
              raise ValidationError, 'All numeric fields must be finite.'
            end
            raise ValidationError, 'width_mm must be > 0.' unless @width_mm > 0.0
            raise ValidationError, 'height_mm must be > 0.' unless @height_mm > 0.0
            raise ValidationError, 'thickness_mm must be > 0.' unless @thickness_mm > 0.0
            raise ValidationError, 'soften_angle_deg must be >= 0.' if @soften_angle_deg.negative?
          end

          def validate_polygon!(pts)
            raise ValidationError, 'Profile must contain at least 3 points.' unless pts.is_a?(Array) && pts.size >= 3

            pts.each do |pt|
              unless pt.is_a?(Array) && pt.size == 2 && pt[0].is_a?(Numeric) && pt[1].is_a?(Numeric)
                raise ValidationError, 'Each profile point must be a numeric [x_mm, y_mm] pair.'
              end
              raise ValidationError, 'Profile point coordinates must be finite.' unless pt[0].finite? && pt[1].finite?
            end

            validate_no_zero_edges!(pts, tol_sq: EDGE_TOL_MM_SQ)
            validate_no_self_intersections!(pts)

            area = signed_area(pts)
            raise ValidationError, 'Profile polygon has zero area.' unless area.finite? && area.abs > AREA_TOL_MM_SQ
          end

          def validate_transformed_points!(pts_in)
            pts_in.each do |x_in, y_in|
              unless x_in.finite? && y_in.finite?
                raise ValidationError, 'Transformed profile coordinates overflowed floating-point range.'
              end
            end

            edge_tol_in = EDGE_TOL_MM.mm.to_f
            validate_no_zero_edges!(pts_in, tol_sq: edge_tol_in * edge_tol_in)
            inch_scale = 1.0.mm.to_f
            area_tol_in_sq = AREA_TOL_MM_SQ * (inch_scale * inch_scale)
            area = signed_area(pts_in)
            return if area.finite? && area > area_tol_in_sq

            raise ValidationError, 'Transformed profile collapsed or lost CCW orientation.'
          end

          def validate_no_zero_edges!(pts, tol_sq:)
            count = pts.size
            count.times do |i|
              p1 = pts[i]
              p2 = pts[(i + 1) % count]
              dx = p2[0] - p1[0]
              dy = p2[1] - p1[1]
              if ((dx * dx) + (dy * dy)) <= tol_sq
                raise ValidationError, 'Profile contains duplicate or zero-length consecutive points.'
              end
            end
          end

          def validate_no_self_intersections!(pts)
            count = pts.size
            (0...count).each do |i|
              a1 = pts[i]
              a2 = pts[(i + 1) % count]
              ((i + 1)...count).each do |j|
                next if adjacent_edges?(i, j, count)

                b1 = pts[j]
                b2 = pts[(j + 1) % count]
                if segments_intersect?(a1, a2, b1, b2)
                  raise ValidationError, 'Profile polygon must not self-intersect.'
                end
              end
            end
          end

          def adjacent_edges?(idx_a, idx_b, count)
            idx_b == idx_a + 1 || (idx_a.zero? && idx_b == count - 1)
          end

          def segments_intersect?(a1, a2, b1, b2)
            return false if bounding_boxes_disjoint?(a1, a2, b1, b2)

            d1 = cross_2d(b1, b2, a1)
            d2 = cross_2d(b1, b2, a2)
            d3 = cross_2d(a1, a2, b1)
            d4 = cross_2d(a1, a2, b2)

            return true if opposite_signs?(d1, d2) && opposite_signs?(d3, d4)
            return true if d1.abs <= INTERSECT_EPS && point_on_segment?(b1, b2, a1)
            return true if d2.abs <= INTERSECT_EPS && point_on_segment?(b1, b2, a2)
            return true if d3.abs <= INTERSECT_EPS && point_on_segment?(a1, a2, b1)

            d4.abs <= INTERSECT_EPS && point_on_segment?(a1, a2, b2)
          end

          def bounding_boxes_disjoint?(a1, a2, b1, b2)
            [a1[0], a2[0]].max < [b1[0], b2[0]].min - INTERSECT_EPS ||
              [b1[0], b2[0]].max < [a1[0], a2[0]].min - INTERSECT_EPS ||
              [a1[1], a2[1]].max < [b1[1], b2[1]].min - INTERSECT_EPS ||
              [b1[1], b2[1]].max < [a1[1], a2[1]].min - INTERSECT_EPS
          end

          def cross_2d(origin, pt_a, pt_b)
            ((pt_a[0] - origin[0]) * (pt_b[1] - origin[1])) -
              ((pt_a[1] - origin[1]) * (pt_b[0] - origin[0]))
          end

          def opposite_signs?(val_a, val_b)
            (val_a > INTERSECT_EPS && val_b < -INTERSECT_EPS) ||
              (val_a < -INTERSECT_EPS && val_b > INTERSECT_EPS)
          end

          def point_on_segment?(seg_a, seg_b, pt)
            pt[0] >= [seg_a[0], seg_b[0]].min - INTERSECT_EPS &&
              pt[0] <= [seg_a[0], seg_b[0]].max + INTERSECT_EPS &&
              pt[1] >= [seg_a[1], seg_b[1]].min - INTERSECT_EPS &&
              pt[1] <= [seg_a[1], seg_b[1]].max + INTERSECT_EPS
          end

          def apply_anchor(pts_mm)
            return pts_mm if @anchor == 'origin'

            xs = pts_mm.map(&:first)
            ys = pts_mm.map(&:last)
            min_x, max_x = xs.minmax
            min_y, max_y = ys.minmax
            cx = min_x + ((max_x - min_x) * 0.5)
            cy = min_y + ((max_y - min_y) * 0.5)

            ax, ay = anchor_point(min_x, cx, max_x, min_y, cy, max_y)
            pts_mm.map { |x, y| [x - ax, y - ay] }
          end

          def anchor_point(min_x, cx, max_x, min_y, cy, max_y)
            case @anchor
            when 'bottom_center' then [cx, min_y]
            when 'bottom_left'   then [min_x, min_y]
            when 'bottom_right'  then [max_x, min_y]
            when 'center'        then [cx, cy]
            when 'top_center'    then [cx, max_y]
            when 'top_left'      then [min_x, max_y]
            when 'top_right'     then [max_x, max_y]
            else [0.0, 0.0]
            end
          end

          def apply_mirror(pts_mm)
            return pts_mm unless @mirror_x

            pts_mm.map { |x, y| [-x, y] }
          end

          def apply_rotation(pts_mm)
            return pts_mm if @rotation_deg.zero?

            rad = @rotation_deg.degrees
            cos_a = Math.cos(rad)
            sin_a = Math.sin(rad)
            pts_mm.map do |x, y|
              [(x * cos_a) - (y * sin_a), (x * sin_a) + (y * cos_a)]
            end
          end

          def apply_offset(pts_mm)
            return pts_mm if @offset_x_mm.zero? && @offset_y_mm.zero?

            pts_mm.map { |x, y| [x + @offset_x_mm, y + @offset_y_mm] }
          end

          def ensure_ccw(pts_mm)
            signed_area(pts_mm).negative? ? pts_mm.reverse : pts_mm
          end

          # Translate relative to pts[0] to prevent catastrophic cancellation
          # at large coordinate offsets.
          def signed_area(pts)
            x0, y0 = pts[0]
            total = 0.0
            count = pts.size
            count.times do |i|
              p1 = pts[i]
              p2 = pts[(i + 1) % count]
              x1 = p1[0] - x0
              y1 = p1[1] - y0
              x2 = p2[0] - x0
              y2 = p2[1] - y0
              total += (x1 * y2) - (x2 * y1)
            end
            total * 0.5
          end
        end
      end
    end
  end
end
