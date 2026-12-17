# TASKS - Profile Assembly (Milestone 1: Single Profile Builder)

Kerjakan setiap ticket secara berurutan sesuai protokol `/team-orchestrator`.

## Milestone 1 Tickets

- [x] **M1-T1** `[PI-BUILDER]` Implement `Core::Schema::ProfileSpec` (`src/dev_profile_assembly/core/schema/profile_spec.rb`) and `Core::Schema::AttributeStore` (`src/dev_profile_assembly/core/schema/attribute_store.rb`) per `SPEC.md` (presets, mm-to-inch conversion, CCW winding, JSON serialization, `'DevName_ProfileAssembly'` AttributeDictionary).
- [x] **M1-T2** `[CODEX-3D]` Implement `Core::Geometry::PathExtractor` (`src/dev_profile_assembly/core/geometry/path_extractor.rb`) per `SPEC.md` (validate & order selected `Sketchup::Edge` entities into open polyline or closed loop, handle tolerances and invalid topology errors).
- [x] **M1-T3** `[CODEX-3D]` Implement `Core::Geometry::MiterSweep` (`src/dev_profile_assembly/core/geometry/miter_sweep.rb`) per `SPEC.md` (Z-up local frame, `Geom.intersect_line_plane` miter planes without `followme`, non-planar quad triangulation, outward normals, end caps, softening, `start_operation`/`abort_operation`, AttributeStore save).
- [x] **M1-T4** `[PI-BUILDER]` Implement `Core::Builder` (`src/dev_profile_assembly/core/builder.rb`) and update `src/dev_profile_assembly/main.rb` (`Sketchup.require` without `.rb`, `unless file_loaded?(__FILE__)`, `Extensions -> Profile Assembly` menu, toolbar with `.svg`/`.pdf` platform check).
- [x] **M1-T5** `[AGY-UI]` Implement single-instance `UI::DialogController` (`src/dev_profile_assembly/ui/dialog_controller.rb`), `src/dev_profile_assembly/ui/dialog.html` (presets, mm inputs, anchor, offsets, rotation, mirror, live 2D SVG preview, build trigger), and toolbar icons (`src/dev_profile_assembly/assets/icons/profile_assembly.svg` & `profile_assembly.pdf`).
- [x] **M1-T6** `[AGY-MCP]` Reload plugin in SketchUp Desktop via SketchUp MCP, run live geometry tests (2D open L-path, 3D rising ramp/stair path, closed rectangular loop, AttributeDictionary verification, 1x `Sketchup.undo`), confirm `bundle exec rubocop src/` passes with 0 offenses, and verify clean model state.

## Milestone 2 Tickets (COMPLETED)

- [x] **M2-T1** `[PI-BUILDER]` Implement `Core::Schema::AssemblySpec` (`ProfileMemberSpec`, `ComponentMemberSpec`, `SpanMemberSpec`) in `src/dev_profile_assembly/core/schema/assembly_spec.rb` and extend `Core::Schema::AttributeStore` (`src/dev_profile_assembly/core/schema/attribute_store.rb`) with v2.0 assembly persistence while keeping M1 v1.0 100% backward-compatible.
- [x] **M2-T2** `[CODEX-3D]` Implement `Core::Geometry::PathSampler` (`src/dev_profile_assembly/core/geometry/path_sampler.rb`) for arc-length setback trimming, station generation, and Z-up/sloped transforms, and add `MiterSweep.build_into` without breaking `MiterSweep.build`.
- [x] **M2-T3** `[CODEX-3D]` Implement `Core::Geometry::ComponentPlacer` (`src/dev_profile_assembly/core/geometry/component_placer.rb`) and `Core::Geometry::SpanBuilder` (`src/dev_profile_assembly/core/geometry/span_builder.rb`) targeting caller-provided `Sketchup::Entities` without nested undo operations.
- [x] **M2-T4** `[PI-BUILDER]` Implement `Core::AssemblyBuilder` (`src/dev_profile_assembly/core/assembly_builder.rb`) with `build_from_selection`, `build_from_edges`, and `rebuild_group` in a single atomic undo transaction, and wire M2 `Sketchup.require` entries in `src/dev_profile_assembly/main.rb`.
- [x] **M2-T5** `[AGY-UI]` Extend `UI::DialogController` and `dialog.html` with Single Profile / Assembly mode switcher, assembly preset & member controls, combined 2D SVG preview, and Build/Update Assembly triggers.
- [x] **M2-T6** `[AGY-MCP]` Verify Milestone 2 end-to-end in SketchUp Desktop via SketchUp MCP (M1 regression + M2 railing/fence on L-path, 3D ramp, closed loop, `rebuild_group`, 1x `Sketchup.undo` with 0 orphan definitions), confirm RuboCop 0 offenses, and close Milestone 2 Compound.
