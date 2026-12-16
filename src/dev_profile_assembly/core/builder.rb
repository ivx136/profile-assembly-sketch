# frozen_string_literal: true

module DevName
  module ProfileAssembly
    module Core
      # Orchestrates path extraction and miter sweep without opening a second
      # undo transaction; MiterSweep owns the atomic operation.
      module Builder
        class << self
          def build_from_selection(model, profile_spec)
            validate_model!(model)
            build_from_edges(model, model.selection.to_a, profile_spec)
          end

          def build_from_edges(model, edges, profile_spec)
            validate_model!(model)
            unless profile_spec.is_a?(Schema::ProfileSpec)
              raise Schema::ProfileSpec::ValidationError, 'Expected a ProfileSpec.'
            end

            profile_spec.validate!
            path_data = Geometry::PathExtractor.extract(edges)
            Geometry::MiterSweep.build(model, path_data, profile_spec)
          end

          private

          def validate_model!(model)
            return if model.is_a?(Sketchup::Model)

            raise Geometry::GeometryError, 'Expected a Sketchup::Model.'
          end
        end
      end
    end
  end
end
