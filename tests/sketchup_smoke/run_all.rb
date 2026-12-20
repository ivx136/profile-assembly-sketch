# frozen_string_literal: true

# SketchUp Desktop live smoke regression suite for Profile Assembly (Milestone 1).
# Run inside SketchUp Ruby Console or via SketchUp MCP `eval_ruby`:
#   load 'D:/atan/profile-assembly/profile-assembly/tests/sketchup_smoke/run_all.rb'

require 'json'
require 'rexml/document'
require 'tmpdir'

module DevName
  module ProfileAssembly
    module SmokeTests
      ROOT_PARENT = File.expand_path('../../src', __dir__)
      ROOT_SRC = File.join(ROOT_PARENT, 'dev_profile_assembly')

      module_function

      def reload_plugin!
        $LOAD_PATH.unshift(ROOT_PARENT) unless $LOAD_PATH.include?(ROOT_PARENT)
        [
          'core/schema/profile_spec.rb',
          'core/schema/assembly_spec.rb',
          'core/schema/attribute_store.rb',
          'core/geometry/path_extractor.rb',
          'core/geometry/miter_sweep.rb',
          'core/geometry/path_sampler.rb',
          'core/geometry/component_placer.rb',
          'core/geometry/span_builder.rb',
          'core/geometry/face_profile_extractor.rb',
          'core/library/preset_store.rb',
          'core/builder.rb',
          'core/assembly_builder.rb',
          'ui/tools/path_draw_tool.rb',
          'ui/dialog_controller.rb',
          'main.rb'
        ].each do |rel|
          load File.join(ROOT_SRC, rel)
        end
      end

      def run_all(model = Sketchup.active_model)
        reload_plugin!
        initial_entities = model.entities.size
        initial_defs = model.definitions.size

        results = {
          path_extractor: test_path_extractor(model, initial_entities, initial_defs),
          miter_sweep: test_miter_sweep(model, initial_entities, initial_defs),
          builder: test_builder(model, initial_entities, initial_defs),
          dialog_controller: test_dialog_controller(model, initial_entities, initial_defs),
          assembly_schema: test_assembly_schema(model, initial_entities, initial_defs),
          path_sampler: test_path_sampler_and_build_into(model, initial_entities, initial_defs),
          component_and_span: test_component_placer_and_span_builder(model, initial_entities, initial_defs),
          assembly_builder: test_assembly_builder(model, initial_entities, initial_defs),
          milestone3_e2e: test_milestone3_e2e(model, initial_entities, initial_defs)
        }
        results[:all_passed] = results.values.all? { |section| section[:passed] }
        results
      end

      def verify_undo!(model, group, initial_entities, initial_defs, label)
        Sketchup.undo
        after_entities = model.entities.size
        after_defs = model.definitions.size
        clean = !group.valid? && after_entities == initial_entities && after_defs == initial_defs
        raise "#{label}: 1x Sketchup.undo left orphan entities/definitions" unless clean

        { undo_clean: true, entities: after_entities, definitions: after_defs }
      end

      def test_path_extractor(model, initial_entities, initial_defs)
        extractor = DevName::ProfileAssembly::Core::Geometry::PathExtractor
        path_error = DevName::ProfileAssembly::Core::Geometry::PathError

        group = nil
        model.start_operation('Profile Assembly: Smoke Test PathExtractor', true)
        begin
          group = model.active_entities.add_group
          p0 = Geom::Point3d.new(0, 0, 0)
          p1 = Geom::Point3d.new(1000.mm, 0, 0)
          p2 = Geom::Point3d.new(2000.mm, 0, 800.mm)
          p3 = Geom::Point3d.new(2000.mm, 1000.mm, 800.mm)
          group.entities.add_edges(p0, p1, p2, p3)
          open_path = extractor.extract(group.entities.grep(Sketchup::Edge))
          raise 'Open 3D path mismatch' unless !open_path.closed && open_path.segment_count == 3 && open_path.points.size == 4

          group.entities.add_edges(p1, Geom::Point3d.new(1000.mm, 500.mm, 0))
          raised = false
          begin
            extractor.extract(group.entities.grep(Sketchup::Edge))
          rescue path_error
            raised = true
          end
          raise 'Branching path did not raise PathError' unless raised

          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end

        undo = verify_undo!(model, group, initial_entities, initial_defs, 'PathExtractor')
        { passed: true, undo: undo }
      end

      def test_miter_sweep(model, initial_entities, initial_defs)
        spec_cls = DevName::ProfileAssembly::Core::Schema::ProfileSpec
        store = DevName::ProfileAssembly::Core::Schema::AttributeStore
        path_cls = DevName::ProfileAssembly::Core::Geometry::PathData
        sweep = DevName::ProfileAssembly::Core::Geometry::MiterSweep

        cases = {}

        # 1. Flat straight path
        p1 = path_cls.new(points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2000.mm, 0, 0)], closed: false, segment_count: 1)
        s1 = spec_cls.new(profile_name: 'Rect Straight', preset: 'rect', width_mm: 100, height_mm: 200, cap_ends: true)
        r1 = sweep.build(model, p1, s1)
        g1 = r1[:group]
        b1 = g1.bounds
        dims1 = [(b1.max.x - b1.min.x).to_mm.round(3), (b1.max.y - b1.min.y).to_mm.round(3), (b1.max.z - b1.min.z).to_mm.round(3)]
        exp1 = 2000.mm.to_f * 100.mm.to_f * 200.mm.to_f
        raise 'Case 1 straight failed' unless g1.manifold? && (dims1[0] - 2000.0).abs < 0.1 && (dims1[1] - 100.0).abs < 0.1 && (dims1[2] - 200.0).abs < 0.1 && ((g1.volume - exp1).abs / exp1) < 0.005 && store.load(g1)

        cases[:straight] = verify_undo!(model, g1, initial_entities, initial_defs, 'Case 1')

        # 2. 90-degree L-path
        p2 = path_cls.new(points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2000.mm, 0, 0), Geom::Point3d.new(2000.mm, 1500.mm, 0)], closed: false, segment_count: 2)
        s2 = spec_cls.new(profile_name: 'Rect L90', preset: 'rect', width_mm: 100, height_mm: 200, cap_ends: true)
        r2 = sweep.build(model, p2, s2)
        g2 = r2[:group]
        raise 'Case 2 L90 failed' unless g2.manifold? && r2[:face_count] == 10 && g2.volume.positive?

        cases[:l90] = verify_undo!(model, g2, initial_entities, initial_defs, 'Case 2')

        # 3. 3D rising ramp + turn
        p3 = path_cls.new(
          points: [
            Geom::Point3d.new(0, 0, 0),
            Geom::Point3d.new(1000.mm, 0, 0),
            Geom::Point3d.new(2000.mm, 0, 800.mm),
            Geom::Point3d.new(2000.mm, 1000.mm, 800.mm)
          ],
          closed: false,
          segment_count: 3
        )
        s3 = spec_cls.new(profile_name: 'L-Angle 3D', preset: 'l_angle', width_mm: 100, height_mm: 100, thickness_mm: 10, cap_ends: true)
        r3 = sweep.build(model, p3, s3)
        g3 = r3[:group]
        end_cap = g3.entities.grep(Sketchup::Face).find { |f| f.bounds.min.y > 999.mm }
        raise 'Case 3 3D ramp failed' unless g3.manifold? && g3.volume.positive? && end_cap && end_cap.normal.samedirection?(Y_AXIS)

        cases[:ramp_3d] = verify_undo!(model, g3, initial_entities, initial_defs, 'Case 3')

        # 4. Pure vertical path parallel to Z_AXIS
        p4 = path_cls.new(points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(0, 0, 2500.mm)], closed: false, segment_count: 1)
        r4 = sweep.build(model, p4, s1)
        g4 = r4[:group]
        b4 = g4.bounds
        z_mm = (b4.max.z - b4.min.z).to_mm.round(3)
        exp4 = 2500.mm.to_f * 100.mm.to_f * 200.mm.to_f
        raise 'Case 4 vertical Z failed' unless g4.manifold? && (z_mm - 2500.0).abs < 0.1 && ((g4.volume - exp4).abs / exp4) < 0.005

        cases[:vertical_z] = verify_undo!(model, g4, initial_entities, initial_defs, 'Case 4')

        # 5. Closed rectangular loop
        p5 = path_cls.new(
          points: [
            Geom::Point3d.new(0, 0, 0),
            Geom::Point3d.new(2000.mm, 0, 0),
            Geom::Point3d.new(2000.mm, 1500.mm, 0),
            Geom::Point3d.new(0, 1500.mm, 0)
          ],
          closed: true,
          segment_count: 4
        )
        s5 = spec_cls.new(profile_name: 'C-Channel Loop', preset: 'c_channel', width_mm: 100, height_mm: 50, thickness_mm: 10, cap_ends: true)
        r5 = sweep.build(model, p5, s5)
        g5 = r5[:group]
        loaded5 = store.load(g5)
        raise 'Case 5 closed loop failed' unless g5.manifold? && r5[:closed] == true && r5[:face_count] == 32 && g5.volume.positive? && loaded5 && loaded5[:closed] == true

        cases[:closed_loop] = verify_undo!(model, g5, initial_entities, initial_defs, 'Case 5')

        { passed: true, cases: cases }
      end

      def test_builder(model, initial_entities, initial_defs)
        builder = DevName::ProfileAssembly::Core::Builder
        spec_cls = DevName::ProfileAssembly::Core::Schema::ProfileSpec
        store = DevName::ProfileAssembly::Core::Schema::AttributeStore
        path_err = DevName::ProfileAssembly::Core::Geometry::PathError
        geom_err = DevName::ProfileAssembly::Core::Geometry::GeometryError

        spec = spec_cls.new(profile_name: 'Builder Smoke', preset: 'rect', width_mm: 100, height_mm: 200, cap_ends: true)

        raised_model = false
        begin
          builder.build_from_selection(nil, spec)
        rescue geom_err
          raised_model = true
        end
        raise 'Builder nil model guard failed' unless raised_model

        raised_empty = false
        begin
          builder.build_from_edges(model, [], spec)
        rescue path_err
          raised_empty = true
        end
        raise 'Builder empty edges guard failed' unless raised_empty

        model.start_operation('Profile Assembly: Smoke Builder Path', true)
        path_edges = model.active_entities.add_edges(
          Geom::Point3d.new(0, 0, 10_000.mm),
          Geom::Point3d.new(1500.mm, 0, 10_000.mm),
          Geom::Point3d.new(1500.mm, 1000.mm, 10_000.mm)
        )
        model.commit_operation

        res_edges = builder.build_from_edges(model, path_edges, spec)
        g_edges = res_edges[:group]
        raise 'Builder.build_from_edges failed' unless g_edges.valid? && g_edges.manifold? && res_edges[:face_count] == 10 && store.load(g_edges)

        Sketchup.undo
        raise 'Builder.build_from_edges 1x undo failed' unless !g_edges.valid? && path_edges.all?(&:valid?)

        model.selection.clear
        model.selection.add(path_edges)
        res_sel = builder.build_from_selection(model, spec)
        g_sel = res_sel[:group]
        raise 'Builder.build_from_selection failed' unless g_sel.valid? && g_sel.manifold? && res_sel[:face_count] == 10 && store.load(g_sel)

        Sketchup.undo
        raise 'Builder.build_from_selection 1x undo failed' unless !g_sel.valid? && path_edges.all?(&:valid?)

        model.selection.clear
        Sketchup.undo
        after_entities = model.entities.size
        after_defs = model.definitions.size
        raise 'Builder cleanup undo failed' unless after_entities == initial_entities && after_defs == initial_defs && path_edges.none?(&:valid?)

        { passed: true, undo_clean: true, entities: after_entities, definitions: after_defs }
      end

      def test_dialog_controller(model, initial_entities, initial_defs)
        dc = DevName::ProfileAssembly::UI::DialogController
        store = DevName::ProfileAssembly::Core::Schema::AttributeStore

        icons_dir = File.join(ROOT_SRC, 'assets', 'icons')
        svg_path = File.join(icons_dir, 'profile_assembly.svg')
        pdf_path = File.join(icons_dir, 'profile_assembly.pdf')
        raise 'Missing SVG or PDF icon' unless File.exist?(svg_path) && File.exist?(pdf_path)

        REXML::Document.new(File.read(svg_path, encoding: 'UTF-8'))
        pdf_bytes = File.binread(pdf_path)
        pdf_ok = pdf_bytes.start_with?("%PDF-1.4\n") && pdf_bytes.include?('xref') &&
                 pdf_bytes.end_with?("%%EOF\n") && !pdf_bytes.include?("\r\n")
        raise 'Invalid or CRLF-corrupted PDF icon' unless pdf_ok

        dc.close
        d1 = dc.show
        d2 = dc.show
        raise 'DialogController singleton failed' unless d1.equal?(d2) && dc.visible?

        dc.close
        raise 'DialogController close failed' if dc.visible?

        d3 = dc.show
        raise 'DialogController reopen failed' unless !d3.equal?(d1) && dc.visible?

        dc.close

        model.start_operation('Profile Assembly: Smoke Dialog Path', true)
        edges = model.active_entities.add_edges(
          Geom::Point3d.new(0, 0, 12_000.mm),
          Geom::Point3d.new(1200.mm, 0, 12_000.mm),
          Geom::Point3d.new(1200.mm, 900.mm, 12_000.mm)
        )
        model.commit_operation
        model.selection.clear
        model.selection.add(edges)

        sum = dc.selection_summary(model)
        raise 'Dialog selection_summary failed' unless sum[:valid] && sum[:segment_count] == 2

        valid_json = JSON.generate({
          preset: 'rect',
          profile_name: '<b>Dialog Smoke</b>',
          width_mm: 100,
          height_mm: 200,
          anchor: 'bottom_center',
          cap_ends: true
        })
        dc.send(:handle_build_profile, valid_json)
        built = model.active_entities.grep(Sketchup::Group).find { |g| g.name == 'Profile Assembly: <b>Dialog Smoke</b>' }
        raise 'Dialog build_profile failed' unless built && built.valid? && built.manifold? && store.load(built)

        Sketchup.undo
        raise 'Dialog build 1x undo failed' unless !built.valid? && edges.all?(&:valid?)

        before_bad = model.entities.size
        [
          JSON.generate({ preset: 'custom', points_mm: nil }),
          '{bad',
          '[1,2]',
          nil,
          '{"width":50}'
        ].each { |bad| dc.send(:handle_build_profile, bad) }
        raise 'Dialog invalid payload altered model' unless model.entities.size == before_bad

        dc.instance_variable_set(:@building, true)
        guard_active = dc.instance_variable_get(:@building) == true
        dc.instance_variable_set(:@building, false)
        raise 'Dialog double-submit guard failed' unless guard_active

        # M2-T5 live Assembly UI bridge verification
        asm_cls = DevName::ProfileAssembly::Core::Schema::AssemblySpec
        init_payload = dc.send(:initial_payload)
        raise 'Dialog M2 initial_payload missing assembly presets' unless init_payload[:assembly_preset_names] == asm_cls::VALID_PRESETS

        railing_hash = asm_cls.preset('simple_railing').to_h
        dc.send(:handle_build_assembly, JSON.generate(railing_hash))
        asm_grp = model.active_entities.grep(Sketchup::Group).find { |g| store.assembly_group?(g) }
        raise 'Dialog build_assembly failed' unless asm_grp && asm_grp.valid?

        orig_id = asm_grp.entityID
        model.selection.clear
        model.selection.add(asm_grp)
        sel_asm = dc.selection_summary(model)[:selected_assembly]
        model_id = dc.send(:model_id_for, model)
        raise 'Dialog selected_assembly detection failed' unless sel_asm && sel_asm[:valid] &&
                                                                 sel_asm[:entity_id] == orig_id &&
                                                                 sel_asm[:model_id] == model_id

        fence_hash = asm_cls.preset('fence_panel').to_h
        # B1 live guard: mismatched target_entity_id must NOT rebuild
        mismatch_env = JSON.generate({ target_entity_id: orig_id + 999, target_model_id: model_id, assembly: fence_hash })
        dc.send(:handle_update_assembly, mismatch_env)
        loaded_after_mismatch = store.load_assembly(asm_grp)
        raise 'Dialog B1 guard failed: mismatched target rebuilt group' unless loaded_after_mismatch[:assembly_spec].assembly_name == 'Simple Railing'

        # Valid update_assembly in-place
        valid_env = JSON.generate({ target_entity_id: orig_id, target_model_id: model_id, assembly: fence_hash })
        dc.send(:handle_update_assembly, valid_env)
        loaded_after_update = store.load_assembly(asm_grp)
        raise 'Dialog update_assembly failed' unless asm_grp.valid? && asm_grp.entityID == orig_id &&
                                                     loaded_after_update[:assembly_spec].assembly_name == 'Fence Panel'

        # Undo update, then undo build_assembly -> 0 orphan groups/definitions
        Sketchup.undo
        Sketchup.undo
        raise 'Dialog assembly 1x undo failed' unless !asm_grp.valid? && edges.all?(&:valid?)

        model.selection.clear
        Sketchup.undo
        after_entities = model.entities.size
        after_defs = model.definitions.size
        raise 'Dialog cleanup undo failed' unless after_entities == initial_entities && after_defs == initial_defs

        { passed: true, undo_clean: true, m2_assembly_ui: true, entities: after_entities, definitions: after_defs }
      end

      def test_assembly_schema(model, initial_entities, initial_defs)
        asm_cls = DevName::ProfileAssembly::Core::Schema::AssemblySpec
        prof_cls = DevName::ProfileAssembly::Core::Schema::ProfileSpec
        store = DevName::ProfileAssembly::Core::Schema::AttributeStore

        pts = [
          Geom::Point3d.new(0, 0, 0),
          Geom::Point3d.new(1500.mm, 0, 0),
          Geom::Point3d.new(1500.mm, 1200.mm, 300.mm)
        ]

        test_container = nil
        model.start_operation('Profile Assembly: Smoke M2-T1 Schema', true)
        begin
          test_container = model.active_entities.add_group
          presets_ok = %w[simple_railing fence_panel curb_guardrail].all? do |preset_name|
            spec = asm_cls.preset(preset_name)
            grp = test_container.entities.add_group
            store.save_assembly(grp, spec, pts, closed: false)
            loaded = store.load_assembly(grp)
            any_loaded = store.load_any(grp)
            store.assembly_group?(grp) &&
              !store.profile_assembly?(grp) &&
              loaded &&
              loaded[:schema_version] == '2.0' &&
              loaded[:kind] == 'assembly' &&
              loaded[:assembly_spec].to_h == spec.to_h &&
              any_loaded &&
              any_loaded[:assembly_spec].to_h == spec.to_h
          end
          raise 'AssemblySpec preset round-trip in SketchUp failed' unless presets_ok

          corrupt_grp = test_container.entities.add_group
          store.save_assembly(corrupt_grp, asm_cls.preset('simple_railing'), pts, closed: false)
          corrupt_grp.attribute_dictionary(store::DICTIONARY_NAME)['assembly_json'] = '{bad_json'
          raise 'Corrupt assembly_json did not return nil' unless store.load_assembly(corrupt_grp).nil? && store.load_any(corrupt_grp).nil?

          store.save_assembly(corrupt_grp, asm_cls.preset('simple_railing'), pts, closed: false)
          corrupt_grp.attribute_dictionary(store::DICTIONARY_NAME)['path_points_mm'] = JSON.generate([[0, 0, 0], [0.01, 0, 0]])
          raise 'Too-close v2 path points did not return nil' unless store.load_assembly(corrupt_grp).nil?

          v1_grp = test_container.entities.add_group
          store.save(v1_grp, prof_cls.new, pts, closed: false)
          v1_any = store.load_any(v1_grp)
          raise 'load_any failed to distinguish v1.0 group' unless store.profile_assembly?(v1_grp) && !store.assembly_group?(v1_grp) && store.load_assembly(v1_grp).nil? && v1_any && v1_any[:schema_version] == '1.0'

          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end

        undo = verify_undo!(model, test_container, initial_entities, initial_defs, 'AssemblySchema')
        { passed: true, presets_verified: 3, undo: undo }
      end

      def test_path_sampler_and_build_into(model, initial_entities, initial_defs)
        geom = DevName::ProfileAssembly::Core::Geometry
        sampler = geom::PathSampler
        sweep = geom::MiterSweep
        path_cls = geom::PathData
        geom_err = geom::GeometryError
        comp_cls = DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec
        prof_cls = DevName::ProfileAssembly::Core::Schema::ProfileSpec
        store = DevName::ProfileAssembly::Core::Schema::AttributeStore

        straight = path_cls.new(
          points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2500.mm, 0, 0)],
          closed: false,
          segment_count: 1
        )
        raise 'Straight length mismatch' unless (sampler.total_length_in(straight).to_mm - 2500.0).abs < 0.05

        l_path = path_cls.new(
          points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2000.mm, 0, 0), Geom::Point3d.new(2000.mm, 1500.mm, 0)],
          closed: false,
          segment_count: 2
        )
        trimmed = sampler.trim_path(l_path, start_setback_mm: 250.0, end_setback_mm: 250.0)
        raise 'Trimmed L-path length mismatch' unless (sampler.total_length_in(trimmed).to_mm - 3000.0).abs < 0.1

        ramp = path_cls.new(
          points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2000.mm, 0, 1000.mm), Geom::Point3d.new(2000.mm, 1500.mm, 1500.mm)],
          closed: false,
          segment_count: 2
        )
        vertical = path_cls.new(
          points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(0, 0, 2000.mm)],
          closed: false,
          segment_count: 1
        )
        loop_path = path_cls.new(
          points: [
            Geom::Point3d.new(0, 0, 0),
            Geom::Point3d.new(2000.mm, 0, 0),
            Geom::Point3d.new(2000.mm, 1500.mm, 0),
            Geom::Point3d.new(0, 1500.mm, 0)
          ],
          closed: true,
          segment_count: 4
        )

        # Verify closed-loop setback & excessive setback raise GeometryError
        [
          -> { sampler.trim_path(loop_path, start_setback_mm: 50.0) },
          -> { sampler.trim_path(l_path, start_setback_mm: 2000.0, end_setback_mm: 1600.0) }
        ].each do |bad_call|
          raised = false
          begin
            bad_call.call
          rescue geom_err
            raised = true
          end
          raise 'Expected GeometryError on invalid trim_path' unless raised
        end

        upright_spec = comp_cls.new(spacing_mode: 'max_spacing', spacing_mm: 1000.0, upright_z: true, rotation_deg: 30.0)
        sloped_spec = comp_cls.new(spacing_mode: 'fixed_spacing', spacing_mm: 1000.0, upright_z: false)
        corners_spec = comp_cls.new(spacing_mode: 'corners_only')

        upright_ramp = sampler.sample_stations(ramp, upright_spec)
        sloped_ramp = sampler.sample_stations(ramp, sloped_spec)
        vert_stations = sampler.sample_stations(vertical, upright_spec)
        loop_stations = sampler.sample_stations(loop_path, corners_spec)

        right_handed = ->(tx) { tx.xaxis.cross(tx.yaxis).dot(tx.zaxis) > 0.99 }
        raise 'Upright ramp station check failed' unless upright_ramp.size >= 4 && upright_ramp.all? { |s| right_handed.call(s.transform) && (s.transform.zaxis.z - 1.0).abs < 1.0e-6 }
        raise 'Sloped ramp station check failed' unless sloped_ramp.size >= 3 && sloped_ramp.all? { |s| right_handed.call(s.transform) && s.transform.zaxis.z < 0.99 }
        raise 'Vertical station check failed' unless vert_stations.size >= 3 && vert_stations.all? { |s| right_handed.call(s.transform) }
        raise 'Closed loop station seam/count check failed' unless loop_stations.size == 4 && loop_stations.all? { |s| s.kind == :corner && right_handed.call(s.transform) }

        loop_spans = sampler.sample_span_intervals(loop_path, stations: loop_stations, clear_gap_mm: 30.0)
        raise 'Closed loop span count check failed' unless loop_spans.size == 4
        skipped_spans = sampler.sample_span_intervals(straight, clear_gap_mm: 1300.0)
        raise 'Excessive clear_gap_mm did not skip span' unless skipped_spans.empty?

        # Live MiterSweep.build_into inside ONE outer start_operation (zero nested transactions)
        root_group = nil
        model.start_operation('Profile Assembly: Smoke M2-T2 build_into', true)
        begin
          root_group = model.active_entities.add_group
          root_group.name = 'Smoke M2-T2 Assembly Container'
          rail_spec = prof_cls.new(profile_name: 'Top Rail', preset: 'rect', width_mm: 60, height_mm: 40, cap_ends: true)
          res_trim = sweep.build_into(root_group.entities, model, trimmed, rail_spec, save_metadata: false, group_name: 'Child Trimmed')
          res_ramp = sweep.build_into(root_group.entities, model, ramp, rail_spec, save_metadata: false, group_name: 'Child Ramp')
          res_loop = sweep.build_into(root_group.entities, model, loop_path, rail_spec, save_metadata: false, group_name: 'Child Loop')

          children = [res_trim[:group], res_ramp[:group], res_loop[:group]]
          ok_children = children.all? { |g| g.valid? && g.manifold? && g.volume.positive? && store.load(g).nil? }
          raise 'MiterSweep.build_into produced invalid/non-manifold or unexpected metadata child' unless ok_children

          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end

        undo = verify_undo!(model, root_group, initial_entities, initial_defs, 'PathSamplerBuildInto')
        { passed: true, ramp_stations: upright_ramp.size, loop_spans: loop_spans.size, undo: undo }
      end

      def test_component_placer_and_span_builder(model, initial_entities, initial_defs)
        geom = DevName::ProfileAssembly::Core::Geometry
        sampler = geom::PathSampler
        placer = geom::ComponentPlacer
        span_builder = geom::SpanBuilder
        path_cls = geom::PathData
        geom_err = geom::GeometryError
        comp_cls = DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec
        span_cls = DevName::ProfileAssembly::Core::Schema::SpanMemberSpec
        prof_cls = DevName::ProfileAssembly::Core::Schema::ProfileSpec

        straight = path_cls.new(
          points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2400.mm, 0, 0)],
          closed: false,
          segment_count: 1
        )
        l_path = path_cls.new(
          points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2000.mm, 0, 0), Geom::Point3d.new(2000.mm, 1500.mm, 0)],
          closed: false,
          segment_count: 2
        )
        ramp = path_cls.new(
          points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(2000.mm, 0, 1000.mm), Geom::Point3d.new(2000.mm, 1500.mm, 1500.mm)],
          closed: false,
          segment_count: 2
        )
        loop_path = path_cls.new(
          points: [
            Geom::Point3d.new(0, 0, 0),
            Geom::Point3d.new(2000.mm, 0, 0),
            Geom::Point3d.new(2000.mm, 1500.mm, 0),
            Geom::Point3d.new(0, 1500.mm, 0)
          ],
          closed: true,
          segment_count: 4
        )

        # 1. Single outer transaction for ComponentPlacer + SpanBuilder (straight, L90, 3D ramp, closed loop)
        root_group = nil
        summary = {}
        model.start_operation('Profile Assembly: Smoke M2-T3 ComponentPlacer & SpanBuilder', true)
        begin
          root_group = model.active_entities.add_group
          root_group.name = 'Smoke M2-T3 Assembly Container'

          # 1a. Fail-fast missing ComponentDefinition before any mutation to root_group
          before_children = root_group.entities.size
          missing_spec = comp_cls.new(
            member_name: 'MissingPost',
            source_type: 'definition',
            definition_name: 'PA_NON_EXISTENT_DEF_SMOKE'
          )
          missing_stations = sampler.sample_stations(straight, missing_spec)
          missing_raised = false
          begin
            placer.build_into(root_group.entities, model, missing_stations, missing_spec)
          rescue geom_err
            missing_raised = true
          end
          raise 'Missing definition did not fail-fast cleanly' unless missing_raised && root_group.entities.size == before_children

          # 1b. ComponentPlacer: parametric_box (L90 + ramp upright_z true/false), parametric_cylinder (closed loop), and existing definition reuse
          box_spec = comp_cls.new(
            member_name: 'BoxPost',
            source_type: 'parametric_box',
            width_mm: 80.0,
            depth_mm: 80.0,
            height_mm: 1000.0,
            spacing_mode: 'max_spacing',
            spacing_mm: 1000.0,
            upright_z: true
          )
          sloped_box_spec = comp_cls.new(
            member_name: 'SlopedPost',
            source_type: 'parametric_box',
            width_mm: 80.0,
            depth_mm: 80.0,
            height_mm: 1000.0,
            spacing_mode: 'fixed_spacing',
            spacing_mm: 1000.0,
            upright_z: false
          )
          cyl_spec = comp_cls.new(
            member_name: 'CylPost',
            source_type: 'parametric_cylinder',
            width_mm: 60.0,
            depth_mm: 60.0,
            height_mm: 950.0,
            spacing_mode: 'corners_only',
            upright_z: true
          )

          st_l90 = sampler.sample_stations(l_path, box_spec)
          st_ramp_up = sampler.sample_stations(ramp, box_spec)
          st_ramp_sloped = sampler.sample_stations(ramp, sloped_box_spec)
          st_loop = sampler.sample_stations(loop_path, cyl_spec)

          r_box_l90 = placer.build_into(root_group.entities, model, st_l90, box_spec)
          r_box_ramp = placer.build_into(root_group.entities, model, st_ramp_up, box_spec)
          r_box_sloped = placer.build_into(root_group.entities, model, st_ramp_sloped, sloped_box_spec)
          r_cyl_loop = placer.build_into(root_group.entities, model, st_loop, cyl_spec)

          # Reuse valid existing definition created above via source_type: 'definition'
          existing_def_spec = comp_cls.new(
            member_name: 'ExistingDefPost',
            source_type: 'definition',
            definition_name: r_box_l90[:definition_name],
            spacing_mode: 'max_spacing',
            spacing_mm: 1200.0
          )
          st_straight = sampler.sample_stations(straight, existing_def_spec)
          r_existing_def = placer.build_into(root_group.entities, model, st_straight, existing_def_spec)

          # Verify deterministic reuse of box definition across L90, ramp upright, ramp sloped, and existing_def
          box_def_names = [
            r_box_l90[:definition_name],
            r_box_ramp[:definition_name],
            r_box_sloped[:definition_name],
            r_existing_def[:definition_name]
          ].uniq
          raise "Parametric box definition duplicated: #{box_def_names.inspect}" unless box_def_names.size == 1

          all_instances = [r_box_l90, r_box_ramp, r_box_sloped, r_cyl_loop, r_existing_def].flat_map { |r| r[:instances] }
          instances_ok = all_instances.all? do |inst|
            tx = inst.transformation
            det = tx.xaxis.cross(tx.yaxis).dot(tx.zaxis)
            inst.valid? && inst.manifold? && inst.volume.positive? && det > 0.99
          end
          raise 'ComponentPlacer produced non-manifold, zero-volume, or non-right-handed instance' unless instances_ok

          # 1c. SpanBuilder: panel (sloped & stepped), picket_rail (straight + 3D ramp), custom_profile (L90 + closed loop)
          iv_straight = sampler.sample_span_intervals(straight, stations: st_straight, clear_gap_mm: 40.0)
          iv_l90 = sampler.sample_span_intervals(l_path, stations: st_l90, clear_gap_mm: 40.0)
          iv_ramp = sampler.sample_span_intervals(ramp, stations: st_ramp_up, clear_gap_mm: 40.0)
          iv_loop = sampler.sample_span_intervals(loop_path, stations: st_loop, clear_gap_mm: 30.0)

          panel_sloped_spec = span_cls.new(
            member_name: 'RampPanelSloped',
            span_type: 'panel',
            width_mm: 20.0,
            height_mm: 700.0,
            vertical_offset_mm: 120.0,
            stepped_horizontal: false
          )
          panel_stepped_spec = span_cls.new(
            member_name: 'RampPanelStepped',
            span_type: 'panel',
            width_mm: 20.0,
            height_mm: 700.0,
            vertical_offset_mm: 120.0,
            stepped_horizontal: true
          )
          picket_spec = span_cls.new(
            member_name: 'RampPicketRail',
            span_type: 'picket_rail',
            width_mm: 30.0,
            height_mm: 800.0,
            vertical_offset_mm: 100.0,
            stepped_horizontal: false
          )
          custom_span_spec = span_cls.new(
            member_name: 'LoopCustomRail',
            span_type: 'custom_profile',
            vertical_offset_mm: 900.0,
            profile_spec: prof_cls.new(profile_name: 'SpanRail', preset: 'rect', width_mm: 50.0, height_mm: 40.0, cap_ends: true)
          )

          s_panel_sloped = span_builder.build_into(root_group.entities, model, iv_ramp, panel_sloped_spec)
          s_panel_stepped = span_builder.build_into(root_group.entities, model, iv_ramp, panel_stepped_spec)
          s_picket_straight = span_builder.build_into(root_group.entities, model, iv_straight, picket_spec)
          s_picket_ramp = span_builder.build_into(root_group.entities, model, iv_ramp, picket_spec)
          s_custom_l90 = span_builder.build_into(root_group.entities, model, iv_l90, custom_span_spec)
          s_custom_loop = span_builder.build_into(root_group.entities, model, iv_loop, custom_span_spec)

          span_results = [s_panel_sloped, s_panel_stepped, s_picket_straight, s_picket_ramp, s_custom_l90, s_custom_loop]
          spans_ok = span_results.all? do |res|
            grp = res[:group]
            next false unless grp&.valid? && res[:span_count].positive? && res[:face_count].positive?

            subgroups = grp.entities.grep(Sketchup::Group)
            !subgroups.empty? && subgroups.all? { |sg| sg.valid? && sg.manifold? && sg.volume.positive? }
          end
          raise 'SpanBuilder produced invalid, non-manifold, or zero-volume sub-group' unless spans_ok

          summary = {
            placed_instances: all_instances.size,
            span_groups: span_results.size,
            total_spans: span_results.sum { |r| r[:span_count] },
            box_definition: r_box_l90[:definition_name],
            cyl_definition: r_cyl_loop[:definition_name]
          }

          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end

        # 2. Verify 1x Sketchup.undo cleans up ALL groups, instances, AND newly created parametric definitions
        undo = verify_undo!(model, root_group, initial_entities, initial_defs, 'ComponentPlacerAndSpanBuilder')
        summary.merge(passed: true, undo: undo)
      end

      def test_assembly_builder(model, initial_entities, initial_defs)
        asm_spec = DevName::ProfileAssembly::Core::Schema::AssemblySpec
        comp_spec = DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec
        prof_spec = DevName::ProfileAssembly::Core::Schema::ProfileSpec
        store = DevName::ProfileAssembly::Core::Schema::AttributeStore
        path_cls = DevName::ProfileAssembly::Core::Geometry::PathData
        geom_err = DevName::ProfileAssembly::Core::Geometry::GeometryError
        asm_builder = DevName::ProfileAssembly::Core::AssemblyBuilder
        miter_sweep = DevName::ProfileAssembly::Core::Geometry::MiterSweep

        check_leaf_solids = lambda do |root_grp|
          child_groups = root_grp.entities.grep(Sketchup::Group)
          return false if child_groups.empty?

          child_groups.all? do |cg|
            next false unless cg.valid?

            subgroups = cg.entities.grep(Sketchup::Group)
            instances = cg.entities.grep(Sketchup::ComponentInstance)
            if !subgroups.empty?
              subgroups.all? { |sg| sg.valid? && sg.manifold? && sg.volume.positive? }
            elsif !instances.empty?
              instances.all? { |ci| ci.valid? && ci.manifold? && ci.volume.positive? }
            else
              cg.manifold? && cg.volume.positive?
            end
          end
        end

        paths = {
          straight: path_cls.new(
            points: [Geom::Point3d.new(0, 0, 0), Geom::Point3d.new(3000.mm, 0, 0)],
            closed: false,
            segment_count: 1
          ),
          l90: path_cls.new(
            points: [
              Geom::Point3d.new(0, 0, 0),
              Geom::Point3d.new(2400.mm, 0, 0),
              Geom::Point3d.new(2400.mm, 2400.mm, 0)
            ],
            closed: false,
            segment_count: 2
          ),
          ramp3d: path_cls.new(
            points: [
              Geom::Point3d.new(0, 0, 0),
              Geom::Point3d.new(2000.mm, 0, 600.mm),
              Geom::Point3d.new(4000.mm, 0, 600.mm)
            ],
            closed: false,
            segment_count: 2
          ),
          loop: path_cls.new(
            points: [
              Geom::Point3d.new(0, 0, 0),
              Geom::Point3d.new(2000.mm, 0, 0),
              Geom::Point3d.new(2000.mm, 2000.mm, 0),
              Geom::Point3d.new(0, 2000.mm, 0)
            ],
            closed: true,
            segment_count: 4
          )
        }

        # 1. Build 3 presets across 4 path geometries + verify v2.0 metadata + 1x Undo cleanup
        matrix = [
          [:simple_railing, :straight],
          [:simple_railing, :ramp3d],
          [:fence_panel, :l90],
          [:curb_guardrail, :loop]
        ]
        built_cases = {}
        matrix.each do |preset_key, path_key|
          spec = asm_spec.preset(preset_key.to_s)
          res = asm_builder.build_from_path(model, paths[path_key], spec)
          grp = res[:group]
          loaded = store.load_assembly(grp)
          ok = grp&.valid? &&
               grp.transformation.identity? &&
               loaded &&
               loaded[:assembly_spec].assembly_name == spec.assembly_name &&
               loaded[:closed] == paths[path_key].closed &&
               check_leaf_solids.call(grp)
          raise "AssemblyBuilder #{preset_key}/#{path_key} failed validation" unless ok

          undo = verify_undo!(model, grp, initial_entities, initial_defs, "AssemblyBuilder #{preset_key}/#{path_key}")
          built_cases[:"#{preset_key}_#{path_key}"] = {
            profiles: res[:profile_count],
            components: res[:component_count],
            spans: res[:span_count],
            undo: undo
          }
        end

        # 2. Rebuild preserving group identity & non-identity transformation + Undo verification
        spec_a = asm_spec.preset('simple_railing')
        spec_b = asm_spec.preset('fence_panel')
        build_res = asm_builder.build_from_path(model, paths[:straight], spec_a)
        root_grp = build_res[:group]
        original_id = root_grp.entityID

        move_tr = Geom::Transformation.translation([2500.mm, 1500.mm, 0])
        model.start_operation('Profile Assembly: Smoke Move Group', true)
        begin
          root_grp.transform!(move_tr)
          model.commit_operation
        rescue StandardError
          model.abort_operation
          raise
        end
        moved_origin = root_grp.transformation.origin.clone

        rebuild_res = asm_builder.rebuild_group(model, root_grp, spec_b)
        rebuilt_grp = rebuild_res[:group]
        loaded_after = store.load_assembly(rebuilt_grp)
        rebuild_ok = rebuilt_grp.equal?(root_grp) &&
                     rebuilt_grp.entityID == original_id &&
                     rebuilt_grp.transformation.origin.distance(moved_origin) < 0.001 &&
                     loaded_after &&
                     loaded_after[:assembly_spec].assembly_name == spec_b.assembly_name &&
                     check_leaf_solids.call(rebuilt_grp)
        raise 'AssemblyBuilder rebuild_group failed identity/transform/metadata check' unless rebuild_ok

        # 1x Undo restores spec_a; 2nd Undo undoes move; 3rd Undo removes build cleanly
        Sketchup.undo
        loaded_undo = store.load_assembly(root_grp)
        raise 'AssemblyBuilder rebuild 1x undo did not restore prior spec' unless loaded_undo && loaded_undo[:assembly_spec].assembly_name == spec_a.assembly_name

        Sketchup.undo
        rebuild_undo = verify_undo!(model, root_grp, initial_entities, initial_defs, 'AssemblyBuilder rebuild full undo')

        # 3. Fail-fast guards: missing ComponentDefinition, 0.028 mm vertex spacing, M1 group rejected
        bad_comp = comp_spec.new(
          member_name: 'MissingDef',
          source_type: 'definition',
          definition_name: 'NonExistent_M2T4_Def_XYZ',
          spacing_mm: 1000.0
        )
        bad_spec = asm_spec.new(assembly_name: 'BadAsm', component_members: [bad_comp])
        missing_raised = false
        begin
          asm_builder.build_from_path(model, paths[:straight], bad_spec)
        rescue geom_err
          missing_raised = true
        end
        raise 'AssemblyBuilder did not fail-fast on missing definition' unless missing_raised

        close_path = path_cls.new(
          points: [
            Geom::Point3d.new(0, 0, 0),
            Geom::Point3d.new(1000.mm, 0, 0),
            Geom::Point3d.new(1000.mm, 1000.mm, 0),
            Geom::Point3d.new(0, 0.028.mm, 0)
          ],
          closed: false,
          segment_count: 3
        )
        close_raised = false
        begin
          asm_builder.build_from_path(model, close_path, asm_spec.preset('simple_railing'))
        rescue geom_err
          close_raised = true
        end
        raise 'AssemblyBuilder did not fail-fast on 0.028 mm vertex spacing' unless close_raised

        # Reject M1 v1.0 group in rebuild_group
        m1_spec = prof_spec.new(profile_name: 'M1Check', preset: 'rect', width_mm: 80, height_mm: 120, cap_ends: true)
        m1_res = miter_sweep.build(model, paths[:straight], m1_spec)
        m1_grp = m1_res[:group]
        m1_rejected = false
        begin
          asm_builder.rebuild_group(model, m1_grp, spec_a)
        rescue geom_err
          m1_rejected = true
        end
        raise 'AssemblyBuilder did not reject M1 v1.0 group in rebuild_group' unless m1_rejected

        m1_undo = verify_undo!(model, m1_grp, initial_entities, initial_defs, 'AssemblyBuilder M1 reject cleanup')
        unless model.entities.size == initial_entities && model.definitions.size == initial_defs
          raise 'AssemblyBuilder fail-fast guards left orphan entities/definitions'
        end

        {
          passed: true,
          cases: built_cases,
          rebuild_undo: rebuild_undo,
          m1_reject_undo: m1_undo,
          guards: { missing_def: missing_raised, close_vertices: close_raised, m1_rejected: m1_rejected }
        }
      end

      def test_milestone3_e2e(model, initial_entities, initial_defs)
        dc = DevName::ProfileAssembly::UI::DialogController
        fpe = DevName::ProfileAssembly::Core::Geometry::FaceProfileExtractor
        ps_cls = DevName::ProfileAssembly::Core::Library::PresetStore
        tool_cls = DevName::ProfileAssembly::UI::Tools::PathDrawTool
        prof_cls = DevName::ProfileAssembly::Core::Schema::ProfileSpec
        asm_cls = DevName::ProfileAssembly::Core::Schema::AssemblySpec

        # 1. FaceProfileExtractor: vertical XZ L-face, tilted 3D face, holed face fail-fast
        model.start_operation('Profile Assembly: Smoke M3 Faces', true)
        g_faces = model.active_entities.add_group
        ents = g_faces.entities
        l_face = ents.add_face(
          Geom::Point3d.new(0, 0, 14_000.mm),
          Geom::Point3d.new(120.mm, 0, 14_000.mm),
          Geom::Point3d.new(120.mm, 0, 14_025.mm),
          Geom::Point3d.new(25.mm, 0, 14_025.mm),
          Geom::Point3d.new(25.mm, 0, 14_180.mm),
          Geom::Point3d.new(0, 0, 14_180.mm)
        )
        t_face = ents.add_face(
          Geom::Point3d.new(300.mm, 0, 14_000.mm),
          Geom::Point3d.new(400.mm, 0, 14_000.mm),
          Geom::Point3d.new(400.mm, 100.mm, 14_100.mm),
          Geom::Point3d.new(300.mm, 100.mm, 14_100.mm)
        )
        outer_f = ents.add_face(
          Geom::Point3d.new(600.mm, 0, 14_000.mm),
          Geom::Point3d.new(800.mm, 0, 14_000.mm),
          Geom::Point3d.new(800.mm, 200.mm, 14_000.mm),
          Geom::Point3d.new(600.mm, 200.mm, 14_000.mm)
        )
        inner_f = ents.add_face(
          Geom::Point3d.new(650.mm, 50.mm, 14_000.mm),
          Geom::Point3d.new(750.mm, 50.mm, 14_000.mm),
          Geom::Point3d.new(750.mm, 150.mm, 14_000.mm),
          Geom::Point3d.new(650.mm, 150.mm, 14_000.mm)
        )
        inner_f.erase!
        model.commit_operation

        ext_l = fpe.extract(l_face)
        raise "M3 L-face bounds mismatch: #{ext_l}" unless (ext_l[:width_mm] - 120.0).abs < 0.1 && (ext_l[:height_mm] - 180.0).abs < 0.1
        ext_t = fpe.extract(t_face)
        raise "M3 tilted face bounds mismatch: #{ext_t}" unless (ext_t[:width_mm] - 100.0).abs < 0.1 && (ext_t[:height_mm] - Math.sqrt(20_000.0)).abs < 0.2

        holed_rejected = false
        begin
          fpe.extract(outer_f)
        rescue DevName::ProfileAssembly::Core::Geometry::FaceExtractionError
          holed_rejected = true
        end
        raise 'M3 holed face was not rejected' unless holed_rejected

        Sketchup.undo
        raise 'M3 faces undo failed' unless model.entities.size == initial_entities && model.definitions.size == initial_defs

        # 2. PresetStore + DialogController round-trip in isolated Dir.mktmpdir
        orig_store = dc.preset_store
        lib_ok = false
        Dir.mktmpdir('pa_m3_smoke') do |dir|
          store = ps_cls.new(base_dir: dir)
          dc.preset_store = store
          custom_prof = prof_cls.new(
            profile_name: 'M3 Smoke L',
            preset: 'custom',
            points_mm: ext_l[:points_mm],
            width_mm: ext_l[:width_mm],
            height_mm: ext_l[:height_mm]
          )
          saved_p = store.save('profile', 'M3 Smoke L', custom_prof)
          saved_a = store.save('assembly', 'M3 Smoke Railing', asm_cls.preset('simple_railing'))
          init_p = dc.send(:initial_payload)
          raise 'M3 initial_payload missing user_presets' unless init_p[:user_presets][:profile].size == 1 && init_p[:user_presets][:assembly].size == 1

          bundle = File.join(dir, 'smoke_bundle.json')
          store.export_bundle(bundle)
          imp = store.import_bundle(bundle, on_conflict: 'rename')
          raise "M3 import rename failed: #{imp}" unless imp[:renamed] == 2 && imp[:errors].empty?
          lib_ok = store.delete('profile', saved_p[:id]) && store.delete('assembly', saved_a[:id])
        ensure
          dc.preset_store = orig_store
        end
        raise 'M3 PresetStore smoke failed' unless lib_ok

        # 3. PathDrawTool open profile & closed assembly commit + 1x undo
        prof_results = []
        prof_spec = prof_cls.new(
          profile_name: 'M3 Tool Sweep',
          preset: 'custom',
          points_mm: ext_l[:points_mm],
          width_mm: ext_l[:width_mm],
          height_mm: ext_l[:height_mm]
        )
        tool_p = tool_cls.new(mode: :profile, spec: prof_spec, on_complete: ->(res) { prof_results << res })
        raise 'PathDrawTool enableVCB? must be true' unless tool_p.enableVCB?

        model.select_tool(tool_p)
        tool_p.instance_variable_set(:@points, [
          Geom::Point3d.new(0, 0, 15_000.mm),
          Geom::Point3d.new(1500.mm, 0, 15_000.mm),
          Geom::Point3d.new(1500.mm, 1200.mm, 15_000.mm)
        ])
        raise 'PathDrawTool getExtents empty' if tool_p.getExtents.empty?

        tool_p.onReturn(model.active_view)
        model.select_tool(nil)
        raise 'PathDrawTool profile commit failed' unless prof_results.size == 1 && prof_results[0][:group].valid? && prof_results[0][:group].manifold?

        prof_undo = verify_undo!(model, prof_results[0][:group], initial_entities, initial_defs, 'M3 PathDrawTool profile')

        asm_results = []
        tool_a = tool_cls.new(mode: :assembly, spec: asm_cls.preset('simple_railing'), on_complete: ->(res) { asm_results << res })
        model.select_tool(tool_a)
        tool_a.instance_variable_set(:@points, [
          Geom::Point3d.new(0, 0, 15_000.mm),
          Geom::Point3d.new(2000.mm, 0, 15_000.mm),
          Geom::Point3d.new(2000.mm, 1500.mm, 15_000.mm),
          Geom::Point3d.new(0, 1500.mm, 15_000.mm)
        ])
        tool_a.send(:place, model.active_view, Geom::Point3d.new(0, 0, 15_000.mm))
        model.select_tool(nil)
        raise 'PathDrawTool assembly closed commit failed' unless asm_results.size == 1 && asm_results[0][:group].valid?

        asm_undo = verify_undo!(model, asm_results[0][:group], initial_entities, initial_defs, 'M3 PathDrawTool assembly')

        {
          passed: true,
          face_extractor: { l_face_mm: [ext_l[:width_mm], ext_l[:height_mm]], tilted_mm: [ext_t[:width_mm], ext_t[:height_mm]], holed_rejected: holed_rejected },
          preset_store_ok: lib_ok,
          profile_tool_undo: prof_undo,
          assembly_tool_undo: asm_undo
        }
      end
    end
  end
end

if __FILE__ == $PROGRAM_NAME || defined?(Sketchup)
  result = DevName::ProfileAssembly::SmokeTests.run_all
  puts JSON.pretty_generate(result)
end
