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
          private_constant :CYLINDER_SEGMENTS, :CYLINDER_SOFTEN_ANGLE_DEG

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
              x_axis = transform.xaxis
              y_axis = transform.yaxis
              z_axis = transform.zaxis
              unless [x_axis, y_axis, z_axis].all? { |axis| axis.respond_to?(:valid?) && axis.valid? }
                raise GeometryError, 'Station transform has an invalid axis.'
              end

              determinant = x_axis.cross(y_axis).dot(z_axis).to_f
              unless determinant.finite? && determinant.positive?
                raise GeometryError, 'Expected a right-handed station transform.'
              end
            end

            def empty_result
              { group: nil, instances: [], instance_count: 0, definition_name: nil }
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
              definition_name = parametric_definition_name(component_spec)
              existing = model.definitions[definition_name]
              return existing if reusable_definition?(existing)

              create_parametric_definition(model, definition_name, component_spec)
            end

            def reusable_definition?(definition)
              definition && definition.valid? && !definition.group? &&
                !definition.image? && definition.entities.any?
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
              rescue StandardError
                remove_definition_quietly(model, definition)
                raise
              end
              definition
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
