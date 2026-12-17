# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      module Geometry
        Sketchup.require 'dev_profile_assembly/core/geometry/path_sampler' unless defined?(PathSampler)
        Sketchup.require 'dev_profile_assembly/core/schema/assembly_spec' unless defined?(Schema::ComponentMemberSpec)

        # Places component instances at sampled stations inside the caller's active transaction.
        module ComponentPlacer
          CYLINDER_SEGMENTS = 24
          CYLINDER_SOFTEN_ANGLE_DEG = 45.0
          MIN_FEATURE_SIZE_IN = 0.001
          DICTIONARY_NAME = 'DevName_ProfileAssembly'
          GENERATOR_ID = 'ComponentPlacer'
          DIMENSION_TOLERANCE_MM = 1.0e-9
          private_constant :CYLINDER_SEGMENTS, :CYLINDER_SOFTEN_ANGLE_DEG, :MIN_FEATURE_SIZE_IN,
                           :DICTIONARY_NAME, :GENERATOR_ID, :DIMENSION_TOLERANCE_MM

          class << self
            def build_into(
              target_entities,
              model,
              stations,
              component_spec,
              assembly_material_name: '',
              assembly_tag_name: '',
              group_name: nil
            )
              validate_arguments!(target_entities, model, component_spec)
              station_list = validate_stations!(stations)
              return empty_result if !component_spec.enabled || station_list.empty?

              validate_parametric_dimensions!(component_spec)
              definition = resolve_definition(model, component_spec)
              build_group(
                target_entities,
                model,
                station_list,
                definition,
                component_spec,
                assembly_material_name: assembly_material_name,
                assembly_tag_name: assembly_tag_name,
                group_name: group_name
              )
            end

            private

            def validate_arguments!(target_entities, model, component_spec)
              raise GeometryError, 'Expected Sketchup::Entities.' unless target_entities.is_a?(Sketchup::Entities)
              raise GeometryError, 'Expected a Sketchup::Model.' unless model.is_a?(Sketchup::Model)

              unless component_spec.is_a?(Schema::ComponentMemberSpec)
                raise GeometryError, 'Expected a ComponentMemberSpec.'
              end

              component_spec.validate!
            end

            def validate_stations!(stations)
              unless stations.is_a?(Enumerable) && !stations.is_a?(Hash)
                raise GeometryError, 'Expected stations to be an Enumerable of PathSampler::Station.'
              end

              station_list = stations.to_a
              station_list.each do |station|
                unless station.is_a?(PathSampler::Station)
                  raise GeometryError, 'Expected each station to be a PathSampler::Station.'
                end

                transform = station.transform
                unless transform.is_a?(Geom::Transformation)
                  raise GeometryError, 'Expected each station transform to be a Geom::Transformation.'
                end

                validate_right_handed_transform!(transform)
              end
              station_list
            end

            def validate_right_handed_transform!(transform)
              unless finite_xyz?(transform.origin)
                raise GeometryError, 'Station transform has a non-finite origin.'
              end

              x_axis = transform.xaxis
              y_axis = transform.yaxis
              z_axis = transform.zaxis
              axes = [x_axis, y_axis, z_axis]
              unless axes.all? { |axis| finite_xyz?(axis) && axis.respond_to?(:valid?) && axis.valid? }
                raise GeometryError, 'Station transform has an invalid or non-finite axis.'
              end

              determinant = x_axis.cross(y_axis).dot(z_axis).to_f
              unless determinant.finite? && determinant.positive?
                raise GeometryError, 'Expected a right-handed station transform.'
              end
            end

            def finite_xyz?(object)
              return false unless object.respond_to?(:x) && object.respond_to?(:y) && object.respond_to?(:z)

              [object.x, object.y, object.z].all? do |value|
                value.respond_to?(:to_f) && value.to_f.finite?
              end
            end

            def empty_result
              { group: nil, instances: [], instance_count: 0, definition_name: nil }
            end

            def validate_parametric_dimensions!(component_spec)
              return if component_spec.source_type == 'definition'

              width_in = component_spec.width_mm.mm.to_f
              depth_in = component_spec.depth_mm.mm.to_f
              height_in = component_spec.height_mm.mm.to_f
              unless [width_in, depth_in, height_in].all?(&:finite?)
                raise GeometryError, 'Parametric component dimensions must be finite.'
              end
              if [width_in, depth_in, height_in].any? { |value| value <= MIN_FEATURE_SIZE_IN }
                raise GeometryError,
                      'Parametric component dimensions must exceed SketchUp tolerance (0.001 in).'
              end
              return unless component_spec.source_type == 'parametric_cylinder'

              chord_in = minimum_ring_chord_in(width_in / 2.0, depth_in / 2.0)
              return if chord_in > MIN_FEATURE_SIZE_IN

              raise GeometryError,
                    'Parametric cylinder ring chord must exceed SketchUp tolerance (0.001 in).'
            end

            def minimum_ring_chord_in(radius_x, radius_y)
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

            def resolve_definition(model, component_spec)
              if component_spec.source_type == 'definition'
                resolve_existing_definition(model, component_spec)
              else
                resolve_parametric_definition(model, component_spec)
              end
            end

            def resolve_existing_definition(model, component_spec)
              definition = model.definitions[component_spec.definition_name]
              if definition.nil? || !definition.valid? || definition.group? || definition.image?
                raise GeometryError,
                      "Component definition '#{component_spec.definition_name}' is missing or invalid."
              end

              definition
            end

            def resolve_parametric_definition(model, component_spec)
              base_name = parametric_definition_name(component_spec)
              existing = find_reusable_parametric_definition(model, base_name, component_spec)
              return existing if existing

              create_parametric_definition(model, next_available_definition_name(model, base_name), component_spec)
            end

            def find_reusable_parametric_definition(model, base_name, component_spec)
              direct = model.definitions[base_name]
              return direct if direct && reusable_definition?(direct, component_spec)

              suffix_pattern = /\A#{Regexp.escape(base_name)}_([1-9]\d*)\z/
              matches = []
              model.definitions.each do |definition|
                match = suffix_pattern.match(definition.name.to_s)
                next unless match
                next unless reusable_definition?(definition, component_spec)

                matches << [match[1].to_i, definition]
              end
              matches.min_by { |pair| pair[0] }&.last
            end

            def next_available_definition_name(model, base_name)
              return base_name if model.definitions[base_name].nil?

              suffix = 1
              loop do
                candidate_name = "#{base_name}_#{suffix}"
                return candidate_name if model.definitions[candidate_name].nil?

                suffix += 1
              end
            end

            def reusable_definition?(definition, component_spec)
              definition.valid? && !definition.group? && !definition.image? &&
                generated_definition_match?(definition, component_spec) &&
                solid_definition?(definition) &&
                parametric_geometry_match?(definition, component_spec)
            end

            def parametric_geometry_match?(definition, component_spec)
              faces = definition.entities.grep(Sketchup::Face)
              edges = definition.entities.grep(Sketchup::Edge)
              return false if faces.empty? || edges.empty?

              actual_positions = extract_validated_unique_positions(faces)
              return false unless actual_positions

              width = component_spec.width_mm.mm.to_f
              depth = component_spec.depth_mm.mm.to_f
              height = component_spec.height_mm.mm.to_f
              return false unless total_extents_match?(actual_positions, width, depth, height)
              return false unless faces_oriented_outward?(faces, height)

              if component_spec.source_type == 'parametric_cylinder'
                cylinder_geometry_match?(faces, edges, actual_positions, width, depth, height)
              else
                box_geometry_match?(faces, edges, actual_positions, width, depth, height)
              end
            end

            def faces_oriented_outward?(faces, height)
              center_z = height / 2.0
              faces.all? do |face|
                next false unless face.respond_to?(:normal)

                normal = face.normal
                next false unless normal.is_a?(Geom::Vector3d) && finite_xyz?(normal) && normal.valid?

                vertices = face.vertices
                inv_count = 1.0 / vertices.size
                cx = vertices.sum { |v| v.position.x.to_f } * inv_count
                cy = vertices.sum { |v| v.position.y.to_f } * inv_count
                cz = vertices.sum { |v| v.position.z.to_f } * inv_count
                outward = Geom::Vector3d.new(cx, cy, cz - center_z)
                outward.valid? && normal.dot(outward).to_f.positive?
              end
            end

            def extract_validated_unique_positions(faces)
              seen_vertices = {}
              positions = []
              faces.each do |face|
                return nil if face.nil? || !face.respond_to?(:vertices)
                return nil if face.respond_to?(:valid?) && !face.valid?

                vertices = face.vertices
                return nil unless vertices.is_a?(Array) && !vertices.empty?

                vertices.each do |vertex|
                  return nil if vertex.nil? || !vertex.respond_to?(:position)
                  return nil if vertex.respond_to?(:valid?) && !vertex.valid?

                  pos = vertex.position
                  return nil unless pos.is_a?(Geom::Point3d) && finite_xyz?(pos)
                  next if seen_vertices.key?(vertex.object_id)

                  seen_vertices[vertex.object_id] = true
                  positions << pos
                end
              end
              positions.empty? ? nil : positions
            end

            def total_extents_match?(positions, width, depth, height)
              xs = positions.map { |pos| pos.x.to_f }
              ys = positions.map { |pos| pos.y.to_f }
              zs = positions.map { |pos| pos.z.to_f }
              half_w = width / 2.0
              half_d = depth / 2.0
              tol = MIN_FEATURE_SIZE_IN

              (xs.max - xs.min - width).abs <= tol &&
                (ys.max - ys.min - depth).abs <= tol &&
                (zs.max - zs.min - height).abs <= tol &&
                (xs.min + half_w).abs <= tol &&
                (xs.max - half_w).abs <= tol &&
                (ys.min + half_d).abs <= tol &&
                (ys.max - half_d).abs <= tol &&
                zs.min.abs <= tol &&
                (zs.max - height).abs <= tol
            end

            def box_geometry_match?(faces, edges, actual_positions, width, depth, height)
              return false unless faces.size == 6 && edges.size == 12 && actual_positions.size == 8
              return false unless faces.all? { |face| face.vertices.size == 4 }

              half_w = width / 2.0
              half_d = depth / 2.0
              expected = [
                Geom::Point3d.new(-half_w, -half_d, 0.0),
                Geom::Point3d.new(half_w, -half_d, 0.0),
                Geom::Point3d.new(half_w, half_d, 0.0),
                Geom::Point3d.new(-half_w, half_d, 0.0),
                Geom::Point3d.new(-half_w, -half_d, height),
                Geom::Point3d.new(half_w, -half_d, height),
                Geom::Point3d.new(half_w, half_d, height),
                Geom::Point3d.new(-half_w, half_d, height)
              ]
              positions_match_one_to_one?(actual_positions, expected, MIN_FEATURE_SIZE_IN)
            end

            def cylinder_geometry_match?(faces, edges, actual_positions, width, depth, height)
              return false unless faces.size == CYLINDER_SEGMENTS + 2 &&
                                  edges.size == CYLINDER_SEGMENTS * 3 &&
                                  actual_positions.size == CYLINDER_SEGMENTS * 2

              quad_count = faces.count { |face| face.vertices.size == 4 }
              cap_count = faces.count { |face| face.vertices.size == CYLINDER_SEGMENTS }
              return false unless quad_count == CYLINDER_SEGMENTS && cap_count == 2

              expected = ring_points(width / 2.0, depth / 2.0, 0.0) +
                         ring_points(width / 2.0, depth / 2.0, height)
              positions_match_one_to_one?(actual_positions, expected, MIN_FEATURE_SIZE_IN)
            end

            def positions_match_one_to_one?(actual_positions, expected_positions, tolerance)
              return false unless actual_positions.size == expected_positions.size

              remaining = actual_positions.dup
              expected_positions.each do |expected|
                match_index = remaining.index { |actual| actual.distance(expected).to_f <= tolerance }
                return false unless match_index

                remaining.delete_at(match_index)
              end
              remaining.empty?
            end

            def generated_definition_match?(definition, component_spec)
              dictionary = definition.attribute_dictionary(DICTIONARY_NAME, false)
              return false unless dictionary
              return false unless dictionary['generated_by'] == GENERATOR_ID
              return false unless dictionary['source_type'] == component_spec.source_type
              return false unless dimension_matches?(dictionary['width_mm'], component_spec.width_mm)
              return false unless dimension_matches?(dictionary['depth_mm'], component_spec.depth_mm)

              dimension_matches?(dictionary['height_mm'], component_spec.height_mm)
            end

            def dimension_matches?(stored_value, expected_value)
              return false unless stored_value.is_a?(Numeric) && stored_value.finite?
              return false unless expected_value.is_a?(Numeric) && expected_value.finite?

              (stored_value.to_f - expected_value.to_f).abs <= DIMENSION_TOLERANCE_MM
            end

            def solid_definition?(definition)
              return definition.manifold? if definition.respond_to?(:manifold?)

              fallback_solid_definition?(definition)
            end

            def fallback_solid_definition?(definition)
              entities = definition.entities
              faces = entities.grep(Sketchup::Face)
              edges = entities.grep(Sketchup::Edge)
              return false if faces.empty? || edges.empty?

              edges.all? { |edge| edge.faces.size == 2 }
            end

            def parametric_definition_name(component_spec)
              prefix = component_spec.source_type == 'parametric_cylinder' ? 'PA_Cyl' : 'PA_Box'
              "#{prefix}_#{format_mm(component_spec.width_mm)}x" \
                "#{format_mm(component_spec.depth_mm)}x#{format_mm(component_spec.height_mm)}"
            end

            def format_mm(value)
              format('%.2f', value.round(2))
            end

            def create_parametric_definition(model, definition_name, component_spec)
              definition = model.definitions.add(definition_name)
              unless definition&.valid?
                raise GeometryError, 'Could not create parametric component definition.'
              end

              begin
                build_parametric_geometry(definition.entities, component_spec)
                write_definition_metadata(definition, component_spec)
              rescue StandardError
                remove_definition_quietly(model, definition)
                raise
              end
              definition
            end

            def write_definition_metadata(definition, component_spec)
              dictionary = definition.attribute_dictionary(DICTIONARY_NAME, true)
              dictionary['generated_by'] = GENERATOR_ID
              dictionary['source_type'] = component_spec.source_type
              dictionary['width_mm'] = component_spec.width_mm
              dictionary['depth_mm'] = component_spec.depth_mm
              dictionary['height_mm'] = component_spec.height_mm
            end

            def remove_definition_quietly(model, definition)
              model.definitions.remove(definition) if model.definitions.respond_to?(:remove)
            rescue StandardError
              nil
            end

            def build_parametric_geometry(entities, component_spec)
              width = component_spec.width_mm.mm.to_f
              depth = component_spec.depth_mm.mm.to_f
              height = component_spec.height_mm.mm.to_f
              if component_spec.source_type == 'parametric_cylinder'
                build_cylinder(entities, width, depth, height)
              else
                build_box(entities, width, depth, height)
              end
            end

            def build_box(entities, width, depth, height)
              x0 = -width / 2.0
              x1 = width / 2.0
              y0 = -depth / 2.0
              y1 = depth / 2.0
              z0 = 0.0
              z1 = height
              bottom = [
                Geom::Point3d.new(x0, y0, z0),
                Geom::Point3d.new(x1, y0, z0),
                Geom::Point3d.new(x1, y1, z0),
                Geom::Point3d.new(x0, y1, z0)
              ]
              top = [
                Geom::Point3d.new(x0, y0, z1),
                Geom::Point3d.new(x1, y0, z1),
                Geom::Point3d.new(x1, y1, z1),
                Geom::Point3d.new(x0, y1, z1)
              ]
              add_oriented_face(entities, bottom, Geom::Vector3d.new(0.0, 0.0, -1.0))
              add_oriented_face(entities, top, Geom::Vector3d.new(0.0, 0.0, 1.0))
              add_oriented_face(
                entities, [bottom[0], bottom[1], top[1], top[0]],
                Geom::Vector3d.new(0.0, -1.0, 0.0)
              )
              add_oriented_face(
                entities, [bottom[2], bottom[3], top[3], top[2]],
                Geom::Vector3d.new(0.0, 1.0, 0.0)
              )
              add_oriented_face(
                entities, [bottom[3], bottom[0], top[0], top[3]],
                Geom::Vector3d.new(-1.0, 0.0, 0.0)
              )
              add_oriented_face(
                entities, [bottom[1], bottom[2], top[2], top[1]],
                Geom::Vector3d.new(1.0, 0.0, 0.0)
              )
            end

            def build_cylinder(entities, width, depth, height)
              radius_x = width / 2.0
              radius_y = depth / 2.0
              bottom = ring_points(radius_x, radius_y, 0.0)
              top = ring_points(radius_x, radius_y, height)
              add_oriented_face(entities, bottom, Geom::Vector3d.new(0.0, 0.0, -1.0))
              add_oriented_face(entities, top, Geom::Vector3d.new(0.0, 0.0, 1.0))

              count = bottom.size
              side_faces = Array.new(count) do |index|
                following = (index + 1) % count
                outward = radial_outward(bottom[index], bottom[following])
                add_oriented_face(
                  entities,
                  [bottom[index], bottom[following], top[following], top[index]],
                  outward
                )
              end
              soften_cylinder_edges(side_faces)
            end

            def ring_points(radius_x, radius_y, height)
              step = 2.0 * Math::PI / CYLINDER_SEGMENTS
              Array.new(CYLINDER_SEGMENTS) do |index|
                angle = step * index
                Geom::Point3d.new(radius_x * Math.cos(angle), radius_y * Math.sin(angle), height)
              end
            end

            def radial_outward(start_point, end_point)
              Geom::Vector3d.new(
                end_point.y - start_point.y,
                start_point.x - end_point.x,
                0.0
              )
            end

            def soften_cylinder_edges(side_faces)
              threshold = CYLINDER_SOFTEN_ANGLE_DEG.degrees
              side_faces.each_with_index do |face, index|
                neighbor = side_faces[(index + 1) % side_faces.size]
                next unless face.normal.angle_between(neighbor.normal) <= threshold

                edge = (face.edges & neighbor.edges).first
                raise GeometryError, 'Missing shared cylinder side edge.' unless edge

                edge.soft = true
                edge.smooth = true
              end
            end

            def add_oriented_face(entities, points, outward)
              face = entities.add_face(points)
              raise GeometryError, 'Could not create parametric component face.' unless face&.valid?

              face.reverse! if face.normal.dot(outward).negative?
              unless face.normal.dot(outward).positive?
                raise GeometryError, 'Could not orient parametric component face outward.'
              end
              face
            end

            def build_group(
              target_entities,
              model,
              stations,
              definition,
              component_spec,
              assembly_material_name:,
              assembly_tag_name:,
              group_name:
            )
              group = target_entities.add_group
              raise GeometryError, 'Could not create component group.' unless group&.valid?

              group.name = resolve_group_name(group_name, component_spec)
              instances = place_instances(group, definition, stations)
              apply_material(group, model, component_spec, assembly_material_name)
              apply_tag(group, model, component_spec, assembly_tag_name)
              {
                group: group,
                instances: instances,
                instance_count: instances.size,
                definition_name: definition.name
              }
            end

            def resolve_group_name(group_name, component_spec)
              custom_name = group_name.to_s
              custom_name.empty? ? "Component: #{component_spec.member_name}" : custom_name
            end

            def place_instances(group, definition, stations)
              stations.map do |station|
                instance = group.entities.add_instance(definition, station.transform)
                raise GeometryError, 'Could not place component instance.' unless instance&.valid?

                instance
              end
            end

            def apply_material(group, model, component_spec, assembly_material_name)
              material_name = effective_name(component_spec.material_name, assembly_material_name)
              return if material_name.empty?

              material = model.materials[material_name]
              group.material = material if material
            end

            def apply_tag(group, model, component_spec, assembly_tag_name)
              tag_name = effective_name(component_spec.tag_name, assembly_tag_name)
              return if tag_name.empty?

              group.layer = model.layers.add(tag_name)
            end

            def effective_name(component_name, assembly_name)
              value = component_name.to_s
              value.empty? ? assembly_name.to_s : value
            end
          end
        end
      end
    end
  end
end
