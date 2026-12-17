# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'json'
require 'time'
require 'tmpdir'

unless defined?(Sketchup)
  module Sketchup; end
end

unless Sketchup.respond_to?(:require)
  module Sketchup
    def self.require(path)
      Kernel.require(path)
    end
  end
end

src_root = File.expand_path('../../src', __dir__)
$LOAD_PATH.unshift(src_root) unless $LOAD_PATH.include?(src_root)

require 'dev_profile_assembly/core/library/preset_store'

class PresetStoreTest < Minitest::Test
  PresetStore = DevName::ProfileAssembly::Core::Library::PresetStore
  LibraryError = DevName::ProfileAssembly::Core::Library::LibraryError
  ProfileSpec = DevName::ProfileAssembly::Core::Schema::ProfileSpec
  AssemblySpec = DevName::ProfileAssembly::Core::Schema::AssemblySpec

  def setup
    @tmpdir = Dir.mktmpdir('preset-store-test')
    @store = PresetStore.new(base_dir: @tmpdir)
  end

  def teardown
    FileUtils.rm_rf(@tmpdir) if @tmpdir && Dir.exist?(@tmpdir)
  end

  def profile_spec(name: 'Rect 100x200', width_mm: 100.0)
    ProfileSpec.new(profile_name: name, preset: 'rect', width_mm: width_mm, height_mm: 200.0)
  end

  def assembly_spec
    AssemblySpec.preset('simple_railing')
  end

  def kind_dir(kind)
    File.join(@store.base_dir, "#{kind}s")
  end

  def test_constants_and_error_hierarchy
    assert_equal '1.0', PresetStore::LIBRARY_VERSION
    assert_equal %w[profile assembly], PresetStore::VALID_KINDS
    assert_equal %w[skip overwrite rename], PresetStore::CONFLICT_MODES
    assert_equal 1_048_576, PresetStore::MAX_IMPORT_BYTES
    assert_operator LibraryError, :<, StandardError
    assert_same LibraryError, PresetStore::LibraryError
  end

  def test_default_base_dir_is_cross_platform_and_injectable
    default_dir = PresetStore.default_base_dir
    assert_kind_of String, default_dir
    refute_empty default_dir

    if File::ALT_SEPARATOR == '\\' || RUBY_PLATFORM.match?(/mswin|mingw|cygwin/i)
      appdata = ENV['APPDATA'].to_s
      unless appdata.strip.empty?
        assert_equal File.join(appdata, 'DevName', 'ProfileAssembly', 'presets'), default_dir
      end
    elsif RUBY_PLATFORM.match?(/darwin/i)
      unless ENV['HOME'].to_s.strip.empty?
        expected = File.join('Library', 'Application Support', 'DevName', 'ProfileAssembly', 'presets')
        assert_includes default_dir, expected
      end
    elsif !ENV['HOME'].to_s.strip.empty?
      assert_includes default_dir, File.join('.local', 'share', 'DevName', 'ProfileAssembly', 'presets')
    end

    assert_equal File.expand_path(@tmpdir), @store.base_dir
  end

  def test_profile_crud_roundtrip_by_id_and_name
    spec = profile_spec(name: 'Window Frame', width_mm: 120.0)
    saved = @store.save('profile', 'Window Frame', spec)
    assert_equal 'window-frame', saved[:id]
    assert_equal 'Window Frame', saved[:name]
    assert_equal 'profile', saved[:kind]
    assert_instance_of ProfileSpec, saved[:spec]
    assert_equal spec.to_h, saved[:spec_hash]
    assert_kind_of String, saved[:updated_at]
    assert Time.iso8601(saved[:updated_at])

    by_id = @store.get('profile', saved[:id])
    assert_equal saved[:id], by_id[:id]
    assert_equal saved[:name], by_id[:name]
    assert_equal saved[:kind], by_id[:kind]
    assert_equal saved[:updated_at], by_id[:updated_at]
    assert_equal spec.to_h, by_id[:spec].to_h
    assert_equal spec.to_h, by_id[:spec_hash]

    by_name = @store.get('profile', 'Window Frame')
    assert_equal saved[:id], by_name[:id]

    assert_equal(
      [{ id: saved[:id], name: 'Window Frame', kind: 'profile', updated_at: saved[:updated_at] }],
      @store.list('profile')
    )
  end

  def test_save_accepts_hash_updates_existing_name_and_lists_sorted
    first = @store.save(
      'profile', 'Zebra Profile',
      'profile_name' => 'Zebra', 'preset' => 'rect', 'width_mm' => 50, 'height_mm' => 80
    )
    second = @store.save('profile', 'alpha Profile', profile_spec(name: 'Alpha').to_h)
    assert_equal %w[alpha-profile zebra-profile], @store.list('profile').map { |record| record[:id] }

    updated = @store.save('profile', 'Zebra Profile', profile_spec(name: 'Zebra Updated', width_mm: 75.0))
    assert_equal first[:id], updated[:id]
    assert_equal 2, @store.list('profile').size
    assert_equal 75.0, @store.get('profile', first[:id])[:spec].width_mm
    assert_equal second[:id], @store.get('profile', 'alpha Profile')[:id]
  end

  def test_ids_are_sanitized_for_reserved_windows_names_unicode_and_traversal
    reserved = @store.save('profile', 'CON', profile_spec)
    refute_equal 'con', reserved[:id].downcase
    assert_match(/\A[a-z0-9][a-z0-9_-]*\z/, reserved[:id])

    unicode = @store.save('profile', '日本語プロファイル', profile_spec)
    assert_match(/\A[a-z0-9][a-z0-9_-]*\z/, unicode[:id])

    traversal = @store.save('profile', '../../escape name', profile_spec)
    assert_match(/\A[a-z0-9][a-z0-9_-]*\z/, traversal[:id])
    profile_prefix = "#{File.join(@store.base_dir, 'profiles')}#{File::SEPARATOR}"
    files = Dir.glob(File.join(@tmpdir, '**', '*'), File::FNM_DOTMATCH).select { |path| File.file?(path) }
    assert(files.all? { |path| path.start_with?(profile_prefix) })
    assert_equal traversal[:id], @store.get('profile', traversal[:name])[:id]
  end

  def test_save_avoids_id_collision_for_names_with_same_slug
    first = @store.save('profile', 'A/B', profile_spec)
    second = @store.save('profile', 'A B', profile_spec)
    refute_equal first[:id], second[:id]
    assert_equal first[:id], @store.get('profile', 'A/B')[:id]
    assert_equal second[:id], @store.get('profile', 'A B')[:id]
  end

  def test_delete_by_id_and_name_with_path_traversal_rejection
    saved = @store.save('profile', 'Delete Me', profile_spec)
    sentinel = File.join(@tmpdir, 'sentinel.json')
    File.write(sentinel, '{}')

    refute @store.delete('profile', '../sentinel')
    refute @store.delete('profile', '..')
    refute @store.delete('profile', '../../sentinel')
    assert_nil @store.get('profile', '../sentinel')
    assert File.exist?(sentinel)

    assert @store.delete('profile', 'Delete Me')
    refute @store.delete('profile', 'Delete Me')
    assert_nil @store.get('profile', saved[:id])

    other = @store.save('profile', 'By Id', profile_spec)
    assert @store.delete('profile', other[:id])
    refute @store.delete('profile', other[:id])
  end

  def test_assembly_crud_roundtrip_and_type_validation
    spec = assembly_spec
    saved = @store.save('assembly', 'Simple Railing', spec)
    assert_equal 'assembly', saved[:kind]
    assert_instance_of AssemblySpec, saved[:spec]
    assert_equal spec.to_h, saved[:spec_hash]

    fetched = @store.get('assembly', 'Simple Railing')
    assert_equal saved[:id], fetched[:id]
    assert_equal saved[:name], fetched[:name]
    assert_equal saved[:kind], fetched[:kind]
    assert_equal saved[:updated_at], fetched[:updated_at]
    assert_equal spec.to_h, fetched[:spec].to_h
    assert_equal saved[:id], @store.get('assembly', saved[:id])[:id]
    assert_empty @store.list('profile')
    assert_equal 1, @store.list('assembly').size

    assert_raises(LibraryError) { @store.save('assembly', 'Empty', {}) }
    assert_raises(LibraryError) { @store.save('assembly', 'Wrong Object', profile_spec) }
    assert_raises(LibraryError) { @store.save('profile', 'Wrong Object', spec) }
  end

  def test_save_kind_and_name_validation_fail_fast
    valid = profile_spec
    ['', '   ', 'x' * 121, "bad\nname", nil, 42].each do |bad_name|
      assert_raises(LibraryError) { @store.save('profile', bad_name, valid) }
    end

    ['widget', nil, 7].each do |bad_kind|
      assert_raises(LibraryError) { @store.list(bad_kind) }
      assert_raises(LibraryError) { @store.get(bad_kind, 'x') }
      assert_raises(LibraryError) { @store.delete(bad_kind, 'x') }
      assert_raises(LibraryError) { @store.save(bad_kind, 'Name', valid) }
    end

    assert_raises(LibraryError) { @store.save('profile', 'Bad', 'unknown' => 1) }
    assert_raises(LibraryError) do
      @store.save('profile', 'Bad', valid.to_h.merge('width_mm' => 0.0))
    end
    assert_raises(LibraryError) { @store.save('profile', 'Bad', 'not a spec') }
    assert_raises(LibraryError) { PresetStore.new(base_dir: '  ') }
    assert_raises(LibraryError) { PresetStore.new(base_dir: 123) }
  end

  def test_atomic_save_leaves_no_temp_files_in_library_directory
    @store.save('profile', 'Atomic One', profile_spec)
    @store.save('profile', 'Atomic One', profile_spec(width_mm: 90.0))
    assert_equal ['atomic-one.json'], Dir.children(kind_dir('profile'))
    assert_equal 1, @store.list('profile').size
    assert_equal 90.0, @store.get('profile', 'Atomic One')[:spec].width_mm
  end

  def test_corrupt_records_are_skipped_in_list_and_rejected_in_get
    valid = @store.save('profile', 'Good Profile', profile_spec)
    dir = kind_dir('profile')
    File.write(File.join(dir, 'broken-json.json'), '{not json')
    File.write(
      File.join(dir, 'wrong-spec.json'),
      JSON.generate(
        'id' => 'wrong-spec', 'name' => 'Wrong Spec', 'kind' => 'profile',
        'spec' => { 'width_mm' => 0.0 }, 'updated_at' => Time.now.utc.iso8601
      )
    )
    File.write(
      File.join(dir, 'wrong-kind.json'),
      JSON.generate(
        'id' => 'wrong-kind', 'name' => 'Wrong Kind', 'kind' => 'assembly',
        'spec' => profile_spec.to_h, 'updated_at' => Time.now.utc.iso8601
      )
    )
    File.write(
      File.join(dir, 'mismatch-id.json'),
      JSON.generate(
        'id' => 'other-id', 'name' => 'Mismatch', 'kind' => 'profile',
        'spec' => profile_spec.to_h, 'updated_at' => Time.now.utc.iso8601
      )
    )

    assert_equal [valid[:id]], @store.list('profile').map { |record| record[:id] }
    %w[broken-json wrong-spec wrong-kind mismatch-id].each do |id|
      assert_raises(LibraryError) { @store.get('profile', id) }
    end
    assert_equal valid[:id], @store.get('profile', 'Good Profile')[:id]
    assert @store.delete('profile', 'broken-json')
    refute File.exist?(File.join(dir, 'broken-json.json'))
  end

  def test_export_and_import_bundle_roundtrip_and_kinds_filter
    @store.save('profile', 'Rail Profile', profile_spec(name: 'Rail Profile', width_mm: 45.0))
    @store.save('assembly', 'My Railing', assembly_spec)
    export_path = File.join(@tmpdir, 'bundle.json')

    bundle = @store.export_bundle(export_path)
    assert_equal '1.0', bundle['library_version']
    assert_equal 1, bundle['profiles'].size
    assert_equal 1, bundle['assemblies'].size
    assert Time.iso8601(bundle['exported_at'])
    assert_equal bundle, JSON.parse(File.read(export_path))
    refute Dir.children(@tmpdir).any? { |name| name.end_with?('.tmp') }

    imported_store = PresetStore.new(base_dir: File.join(@tmpdir, 'imported'))
    summary = imported_store.import_bundle(export_path)
    assert_equal({ imported: 2, skipped: 0, overwritten: 0, renamed: 0, errors: [] }, summary)
    assert_equal @store.get('profile', 'Rail Profile')[:spec_hash], imported_store.get('profile', 'Rail Profile')[:spec_hash]
    assert_equal @store.get('assembly', 'My Railing')[:spec_hash], imported_store.get('assembly', 'My Railing')[:spec_hash]

    profile_only = File.join(@tmpdir, 'profiles_only.json')
    subset = @store.export_bundle(profile_only, kinds: ['profile'])
    assert_equal 1, subset['profiles'].size
    assert_empty subset['assemblies']
    assert_raises(LibraryError) { @store.export_bundle(profile_only, kinds: ['invalid']) }
  end

  def test_import_conflict_modes_skip_overwrite_and_rename
    @store.save('profile', 'Desk Profile', profile_spec(name: 'Desk Profile', width_mm: 60.0))
    original_bundle = File.join(@tmpdir, 'desk_v1.json')
    @store.export_bundle(original_bundle, kinds: ['profile'])

    skip_summary = @store.import_bundle(original_bundle, on_conflict: 'skip')
    assert_equal 0, skip_summary[:imported]
    assert_equal 1, skip_summary[:skipped]
    assert_equal 0, skip_summary[:overwritten]
    assert_equal 0, skip_summary[:renamed]
    assert_equal 60.0, @store.get('profile', 'Desk Profile')[:spec].width_mm

    updated = profile_spec(name: 'Desk Profile', width_mm: 72.5)
    File.write(
      original_bundle,
      JSON.generate(
        'library_version' => '1.0',
        'exported_at' => Time.now.utc.iso8601,
        'profiles' => [{ 'name' => 'Desk Profile', 'spec' => updated.to_h }],
        'assemblies' => []
      )
    )
    overwrite_summary = @store.import_bundle(original_bundle, on_conflict: 'overwrite')
    assert_equal 0, overwrite_summary[:imported]
    assert_equal 1, overwrite_summary[:overwritten]
    assert_equal 72.5, @store.get('profile', 'Desk Profile')[:spec].width_mm
    assert_equal 1, @store.list('profile').size

    rename_bundle = File.join(@tmpdir, 'rename.json')
    File.write(
      rename_bundle,
      JSON.generate(
        'library_version' => '1.0',
        'exported_at' => Time.now.utc.iso8601,
        'profiles' => [
          { 'name' => 'Desk Profile', 'spec' => profile_spec(name: 'Desk Profile', width_mm: 80.0).to_h }
        ],
        'assemblies' => []
      )
    )
    first_rename = @store.import_bundle(rename_bundle, on_conflict: 'rename')
    assert_equal 0, first_rename[:imported]
    assert_equal 1, first_rename[:renamed]
    second_rename = @store.import_bundle(rename_bundle, on_conflict: 'rename')
    assert_equal 1, second_rename[:renamed]

    names = @store.list('profile').map { |record| record[:name] }
    assert_equal ['Desk Profile', 'Desk Profile (2)', 'Desk Profile (3)'], names.sort
    assert_equal 80.0, @store.get('profile', 'Desk Profile (2)')[:spec].width_mm
    assert_equal 80.0, @store.get('profile', 'Desk Profile (3)')[:spec].width_mm
    assert_equal 72.5, @store.get('profile', 'Desk Profile')[:spec].width_mm
  end

  def test_import_collects_per_entry_errors_and_continues
    bundle_path = File.join(@tmpdir, 'mixed.json')
    File.write(
      bundle_path,
      JSON.generate(
        'library_version' => '1.0',
        'exported_at' => Time.now.utc.iso8601,
        'profiles' => [
          { 'name' => 'Valid Profile', 'spec' => profile_spec.to_h },
          { 'name' => 'Broken Width', 'spec' => profile_spec.to_h.merge('width_mm' => -5.0) },
          { 'name' => '', 'spec' => profile_spec.to_h },
          { 'name' => 'Unknown Key', 'spec' => profile_spec.to_h.merge('bogus' => true) },
          'not-an-object'
        ],
        'assemblies' => [{ 'executable' => 'nope' }]
      )
    )

    summary = @store.import_bundle(bundle_path)
    assert_equal 1, summary[:imported]
    assert_equal 5, summary[:errors].size
    assert_equal 1, @store.list('profile').size
    assert_equal 'Valid Profile', @store.list('profile').first[:name]
    assert(summary[:errors].all? { |message| message.is_a?(String) && !message.empty? })
  end

  def test_import_derives_name_when_bundle_entry_omits_name
    bundle_path = File.join(@tmpdir, 'derived.json')
    File.write(
      bundle_path,
      JSON.generate(
        'library_version' => '1.0',
        'exported_at' => Time.now.utc.iso8601,
        'profiles' => [{ 'spec' => profile_spec(name: 'Derived Profile').to_h }],
        'assemblies' => [{ 'spec' => assembly_spec.to_h }]
      )
    )

    summary = @store.import_bundle(bundle_path)
    assert_equal 2, summary[:imported]
    assert_empty summary[:errors]
    assert_equal 'Derived Profile', @store.get('profile', 'Derived Profile')[:name]
    assert_equal 'Simple Railing', @store.get('assembly', 'Simple Railing')[:name]
  end

  def test_import_bundle_rejects_global_invalid_inputs
    assert_raises(LibraryError) { @store.import_bundle(File.join(@tmpdir, 'missing.json')) }

    bad_json = File.join(@tmpdir, 'bad.json')
    File.write(bad_json, '{broken')
    assert_raises(LibraryError) { @store.import_bundle(bad_json) }

    wrong_version = File.join(@tmpdir, 'version.json')
    File.write(wrong_version, JSON.generate('library_version' => '2.0', 'profiles' => [], 'assemblies' => []))
    assert_raises(LibraryError) { @store.import_bundle(wrong_version) }
    File.write(wrong_version, JSON.generate('profiles' => [], 'assemblies' => []))
    assert_raises(LibraryError) { @store.import_bundle(wrong_version) }

    not_object = File.join(@tmpdir, 'array.json')
    File.write(not_object, '[]')
    assert_raises(LibraryError) { @store.import_bundle(not_object) }

    bad_collection = File.join(@tmpdir, 'collection.json')
    File.write(
      bad_collection,
      JSON.generate('library_version' => '1.0', 'profiles' => {}, 'assemblies' => [])
    )
    assert_raises(LibraryError) { @store.import_bundle(bad_collection) }

    valid_bundle = File.join(@tmpdir, 'valid.json')
    File.write(
      valid_bundle,
      JSON.generate('library_version' => '1.0', 'profiles' => [], 'assemblies' => [])
    )
    assert_raises(LibraryError) { @store.import_bundle(valid_bundle, on_conflict: 'merge') }
    assert_raises(LibraryError) { @store.export_bundle('') }
  end

  def test_import_bundle_enforces_max_import_bytes
    base = JSON.generate('library_version' => '1.0', 'profiles' => [], 'assemblies' => [])
    exact = File.join(@tmpdir, 'exact.json')
    File.write(exact, base + (' ' * (PresetStore::MAX_IMPORT_BYTES - base.bytesize)))
    assert_equal PresetStore::MAX_IMPORT_BYTES, File.size(exact)
    summary = @store.import_bundle(exact)
    assert_equal({ imported: 0, skipped: 0, overwritten: 0, renamed: 0, errors: [] }, summary)

    too_big = File.join(@tmpdir, 'too_big.json')
    File.write(too_big, base + (' ' * (PresetStore::MAX_IMPORT_BYTES - base.bytesize + 1)))
    assert_equal PresetStore::MAX_IMPORT_BYTES + 1, File.size(too_big)
    assert_raises(LibraryError) { @store.import_bundle(too_big) }
  end

  def test_list_handles_missing_directory_and_only_corrupt_files
    assert_empty @store.list('profile')
    assert_empty @store.list('assembly')
    assert_nil @store.get('profile', 'missing')
    refute @store.delete('profile', 'missing')

    dir = kind_dir('profile')
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'junk.json'), 'not-json')
    assert_empty @store.list('profile')
  end
end
