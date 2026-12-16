# TASKS - Profile Assembly (Milestone 1: Single Profile Builder)

Kerjakan setiap ticket secara berurutan sesuai protokol `/team-orchestrator`.

## Milestone 1 Tickets

- [x] **M1-T1** `[PI-BUILDER]` Implement `Core::Schema::ProfileSpec` (`src/dev_profile_assembly/core/schema/profile_spec.rb`) and `Core::Schema::AttributeStore` (`src/dev_profile_assembly/core/schema/attribute_store.rb`) per `SPEC.md` (presets, mm-to-inch conversion, CCW winding, JSON serialization, `'DevName_ProfileAssembly'` AttributeDictionary).
- [x] **M1-T2** `[CODEX-3D]` Implement `Core::Geometry::PathExtractor` (`src/dev_profile_assembly/core/geometry/path_extractor.rb`) per `SPEC.md` (validate & order selected `Sketchup::Edge` entities into open polyline or closed loop, handle tolerances and invalid topology errors).
- [ ] **M1-T3** `[CODEX-3D]` Implement `Core::Geometry::MiterSweep` (`src/dev_profile_assembly/core/geometry/miter_sweep.rb`) per `SPEC.md` (Z-up local frame, `Geom.intersect_line_plane` miter planes without `followme`, non-planar quad triangulation, outward normals, end caps, softening, `start_operation`/`abort_operation`, AttributeStore save).
- [ ] **M1-T4** `[PI-BUILDER]` Implement `Core::Builder` (`src/dev_profile_assembly/core/builder.rb`) and update `src/dev_profile_assembly/main.rb` (`Sketchup.require` without `.rb`, `unless file_loaded?(__FILE__)`, `Extensions -> Profile Assembly` menu, toolbar with `.svg`/`.pdf` platform check).
- [ ] **M1-T5** `[AGY-UI]` Implement single-instance `UI::DialogController` (`src/dev_profile_assembly/ui/dialog_controller.rb`), `src/dev_profile_assembly/ui/dialog.html` (presets, mm inputs, anchor, offsets, rotation, mirror, live 2D SVG preview, build trigger), and toolbar icons (`src/dev_profile_assembly/assets/icons/profile_assembly.svg` & `profile_assembly.pdf`).
- [ ] **M1-T6** `[AGY-MCP]` Reload plugin in SketchUp Desktop via SketchUp MCP, run live geometry tests (2D open L-path, 3D rising ramp/stair path, closed rectangular loop, AttributeDictionary verification, 1x `Sketchup.undo`), confirm `bundle exec rubocop src/` passes with 0 offenses, and verify clean model state.
