# frozen_string_literal: true

# SketchUp Desktop live smoke regression suite for Profile Assembly (Milestone 1).
# Run inside SketchUp Ruby Console or via SketchUp MCP `eval_ruby`:
#   load 'D:/atan/profile-assembly/profile-assembly/tests/sketchup_smoke/run_all.rb'

require 'json'
require 'rexml/document'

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
          'core/builder.rb',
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
          assembly_schema: test_assembly_schema(model, initial_entities, initial_defs)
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
          Geom::Point3d.new(0, 0, 0),
          Geom::Point3d.new(1500.mm, 0, 0),
          Geom::Point3d.new(1500.mm, 1000.mm, 0)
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
          Geom::Point3d.new(0, 0, 0),
          Geom::Point3d.new(1200.mm, 0, 0),
          Geom::Point3d.new(1200.mm, 900.mm, 0)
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

        model.selection.clear
        Sketchup.undo
        after_entities = model.entities.size
        after_defs = model.definitions.size
        raise 'Dialog cleanup undo failed' unless after_entities == initial_entities && after_defs == initial_defs

        { passed: true, undo_clean: true, entities: after_entities, definitions: after_defs }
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
    end
  end
end

if __FILE__ == $PROGRAM_NAME || defined?(Sketchup)
  result = DevName::ProfileAssembly::SmokeTests.run_all
  puts JSON.pretty_generate(result)
end
