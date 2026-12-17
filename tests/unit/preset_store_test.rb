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
    @outside_dirs = []
    @store = PresetStore.new(base_dir: @tmpdir)
  end

  def teardown
    FileUtils.rm_rf(@tmpdir) if @tmpdir && Dir.exist?(@tmpdir)
    @outside_dirs.each do |dir|
      FileUtils.rm_rf(dir) if dir && Dir.exist?(dir)
    end
  end

  def profile_spec(name: 'Rect 100x200', width_mm: 100.0)
    ProfileSpec.new(profile_name: name, preset: 'rect', width_mm: width_mm, height_mm: 200.0)
  end

  def assembly_spec
    AssemblySpec.preset('simple_railing')
  end

  def kind_dir(kind)
    directory = { 'profile' => 'profiles', 'assembly' => 'assemblies' }.fetch(kind)
    File.join(@store.base_dir, directory)
  end

  def windows_platform?
    File::ALT_SEPARATOR == '\\' || RUBY_PLATFORM.match?(/mswin|mingw|cygwin/i)
  end

  def make_outside_dir
    dir = Dir.mktmpdir('preset-store-outside')
    @outside_dirs << dir
    dir
  end

  def create_directory_link(target, link)
    if windows_platform?
      command = ['cmd', '/c', 'mklink', '/J', link.tr('/', '\\'), target.tr('/', '\\')]
      ok = system(*command, out: File::NULL, err: File::NULL)
      raise "Failed to create directory link: #{link}" unless ok
    else
      File.symlink(target, link)
    end
  end

  def create_preset_link(target_dir:, target_file:, link:)
    if windows_platform?
      create_directory_link(target_dir, link)
    else
      File.symlink(target_file, link)
    end
  end

  def stub_singleton_method(mod, name, replacement)
    singleton = class << mod; self; end
    original = mod.method(name)
    singleton.send(:define_method, name) do |*args, **kwargs, &block|
      replacement.call(*args, **kwargs, &block)
    end
    yield
  ensure
    singleton.send(:define_method, name, original)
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

  def test_rename_failure_preserves_existing_record_and_cleans_temp_file
    @store.save('profile', 'Atomic Guard', profile_spec(width_mm: 55.0))
    path = File.join(kind_dir('profile'), 'atomic-guard.json')
    original_content = File.binread(path)
    renamer = lambda do |_source, destination|
      raise Errno::EACCES, "injected rename failure for #{destination}"
    end

    error = stub_singleton_method(File, :rename, renamer) do
      assert_raises(LibraryError) do
        @store.save('profile', 'Atomic Guard', profile_spec(width_mm: 99.0))
      end
    end
    assert_includes error.message, 'Unable to write'
    assert_equal original_content, File.binread(path)
    assert_equal ['atomic-guard.json'], Dir.children(kind_dir('profile')).sort
    assert_equal 55.0, @store.get('profile', 'Atomic Guard')[:spec].width_mm
  end

  def test_identifier_resolver_handles_id_name_collision_and_ambiguity
    first = @store.save('profile', 'A B', profile_spec(name: 'A B'))
    second = @store.save('profile', 'a-b', profile_spec(name: 'a-b'))
    assert_equal 'a-b', first[:id]
    refute_equal first[:id], second[:id]

    get_error = assert_raises(LibraryError) { @store.get('profile', 'a-b') }
    assert_includes get_error.message.downcase, 'ambiguous'
    delete_error = assert_raises(LibraryError) { @store.delete('profile', 'a-b') }
    assert_includes delete_error.message.downcase, 'ambiguous'
    assert_equal 2, @store.list('profile').size
    assert_equal first[:id], @store.get('profile', 'A B')[:id]
    assert_equal second[:id], @store.get('profile', second[:id])[:id]

    assert @store.delete('profile', 'A B')
    assert_nil @store.get('profile', 'A B')
    assert_equal second[:id], @store.get('profile', 'a-b')[:id]
    assert @store.delete('profile', 'a-b')
    assert_empty @store.list('profile')
  end

  def test_identifier_resolution_is_case_sensitive_for_ids_and_names
    saved = @store.save('profile', 'Case Name', profile_spec)
    assert_equal 'case-name', saved[:id]
    assert_nil @store.get('profile', 'CASE-NAME')
    assert_nil @store.get('profile', 'case name')
    refute @store.delete('profile', 'CASE-NAME')
    assert_equal saved[:id], @store.get('profile', 'case-name')[:id]
  end

  def test_identifier_resolution_propagates_read_io_errors
    first = @store.save('profile', 'Alpha', profile_spec)
    second = @store.save('profile', 'alpha', profile_spec)
    blocked = File.join(kind_dir('profile'), 'alpha.json')
    original_open = File.method(:open)
    failing_open = lambda do |path, *args, **kwargs, &block|
      if File.expand_path(path.to_s) == blocked
        raise Errno::EACCES, "injected read failure for #{path}"
      end

      original_open.call(path, *args, **kwargs, &block)
    end

    stub_singleton_method(File, :open, failing_open) do
      assert_raises(LibraryError) { @store.get('profile', 'alpha') }
      assert_raises(LibraryError) { @store.delete('profile', 'alpha') }
    end

    assert_equal 2, @store.list('profile').size
    listed_ids = @store.list('profile').map { |record| record[:id] }.sort
    assert_equal [first[:id], second[:id]].sort, listed_ids
    assert_equal second[:id], @store.get('profile', second[:id])[:id]
  end

  def test_posix_containment_preserves_literal_backslashes_and_checks_symlink_prefixes
    link = '/data/rail\archive/link'
    stat = Struct.new(:directory?, :symlink?)
    lookup = ->(path) { stat.new(path != link, path == link) }

    stub_singleton_method(@store, :windows_platform?, -> { false }) do
      stub_singleton_method(File, :expand_path, ->(path) { path }) do
        stub_singleton_method(File, :lstat, lookup) do
          error = assert_raises(LibraryError) do
            @store.send(:validate_directory_chain!, "#{link}/presets")
          end
          assert_includes error.message, link
        end
      end
      assert_equal ['/', '/data', '/data/rail\archive'], @store.send(:each_path_prefix, '//data/rail\archive')
      refute @store.send(:contained_path?, link, '/data/rail')
      refute @store.send(:same_path?, link, '/data/rail/archive/link')
    end
  end

  def test_containment_rejects_symlinks_and_junctions
    outside = make_outside_dir
    outside_record = File.join(outside, 'escaped.json')
    File.write(
      outside_record,
      JSON.generate(
        'id' => 'evil', 'name' => 'Escaped', 'kind' => 'profile',
        'spec' => profile_spec.to_h, 'updated_at' => Time.now.utc.iso8601
      )
    )

    linked_base = File.join(@tmpdir, 'linked-base')
    create_directory_link(outside, linked_base)
    assert_raises(LibraryError) { PresetStore.new(base_dir: linked_base) }

    base = File.join(@tmpdir, 'store')
    FileUtils.mkdir_p(base)
    create_directory_link(outside, File.join(base, 'profiles'))
    linked_store = PresetStore.new(base_dir: base)
    assert_raises(LibraryError) { linked_store.list('profile') }
    assert_raises(LibraryError) { linked_store.save('profile', 'Blocked', profile_spec) }
    assert_raises(LibraryError) { linked_store.get('profile', 'evil') }
    assert_raises(LibraryError) { linked_store.delete('profile', 'evil') }
    assert File.exist?(outside_record)

    base2 = File.join(@tmpdir, 'store2')
    dir2 = File.join(base2, 'profiles')
    FileUtils.mkdir_p(dir2)
    store2 = PresetStore.new(base_dir: base2)
    link_path = File.join(dir2, 'evil.json')
    create_preset_link(target_dir: outside, target_file: outside_record, link: link_path)
    assert_empty store2.list('profile')
    assert_raises(LibraryError) { store2.get('profile', 'evil') }
    assert_raises(LibraryError) { store2.delete('profile', 'evil') }
    assert File.exist?(outside_record)

    saved = store2.save('profile', 'Write Guard', profile_spec)
    write_path = File.join(dir2, "#{saved[:id]}.json")
    File.delete(write_path)
    create_preset_link(target_dir: outside, target_file: outside_record, link: write_path)
    assert_raises(LibraryError) do
      store2.save('profile', 'Write Guard', profile_spec(width_mm: 88.0))
    end
    assert File.exist?(outside_record)
  end

  def test_import_and_export_reject_symlink_bundle_paths
    outside = make_outside_dir
    actual_bundle = File.join(outside, 'bundle.json')
    File.write(
      actual_bundle,
      JSON.generate('library_version' => '1.0', 'profiles' => [], 'assemblies' => [])
    )
    linked_bundle = File.join(@tmpdir, 'linked_bundle.json')
    create_preset_link(target_dir: outside, target_file: actual_bundle, link: linked_bundle)
    assert_raises(LibraryError) { @store.import_bundle(linked_bundle) }

    export_target = File.join(outside, 'export_target.json')
    File.write(export_target, 'ORIGINAL')
    linked_export = File.join(@tmpdir, 'linked_export.json')
    create_preset_link(target_dir: outside, target_file: export_target, link: linked_export)
    assert_raises(LibraryError) { @store.export_bundle(linked_export) }
    assert_equal 'ORIGINAL', File.read(export_target)
  end

  def test_import_and_export_reject_symlink_parent_directories
    outside = make_outside_dir
    actual_bundle = File.join(outside, 'bundle.json')
    File.write(
      actual_bundle,
      JSON.generate('library_version' => '1.0', 'profiles' => [], 'assemblies' => [])
    )
    linked_parent = File.join(@tmpdir, 'linked-parent')
    create_directory_link(outside, linked_parent)

    assert_raises(LibraryError) do
      @store.import_bundle(File.join(linked_parent, 'bundle.json'))
    end
    export_target = File.join(outside, 'exported_from_linked_parent.json')
    assert_raises(LibraryError) do
      @store.export_bundle(File.join(linked_parent, 'exported_from_linked_parent.json'))
    end
    refute File.exist?(export_target)
    assert File.exist?(actual_bundle)
  end

  def test_save_rejects_records_exceeding_max_record_bytes
    huge_spec = ProfileSpec.new(
      profile_name: 'Huge', preset: 'rect', width_mm: 100.0, height_mm: 200.0,
      material_name: 'x' * (PresetStore::MAX_RECORD_BYTES + 100)
    )
    assert_raises(LibraryError) { @store.save('profile', 'Huge', huge_spec) }
    assert_empty @store.list('profile')
    files = Dir.glob(File.join(@tmpdir, '**', '*'), File::FNM_DOTMATCH).select { |path| File.file?(path) }
    assert_empty files
  end

  def test_oversized_record_file_is_rejected_before_reading_payload
    dir = kind_dir('profile')
    FileUtils.mkdir_p(dir)
    oversized = File.join(dir, 'huge-record.json')
    payload = {
      'id' => 'huge-record', 'name' => 'Huge Record', 'kind' => 'profile',
      'spec' => profile_spec.to_h, 'updated_at' => Time.now.utc.iso8601,
      'padding' => 'x' * (PresetStore::MAX_RECORD_BYTES + 64)
    }
    File.write(oversized, JSON.generate(payload))
    assert_empty @store.list('profile')
    assert_raises(LibraryError) { @store.get('profile', 'huge-record') }

    tiny = File.join(@tmpdir, 'tiny.txt')
    File.write(tiny, 'tiny')
    fake_stat = Struct.new(:size) do
      def file?
        true
      end
    end.new(100)
    read_called = false
    fake_file = Object.new
    fake_file.define_singleton_method(:stat) { fake_stat }
    fake_file.define_singleton_method(:read) do |_length|
      read_called = true
      'x' * 100
    end
    stub_singleton_method(File, :open, lambda { |_path, _mode, &block|
      block.call(fake_file)
    }) do
      assert_raises(LibraryError) do
        @store.send(:read_limited_file, tiny, 10, label: 'test file')
      end
    end
    refute read_called

    limited_stat = Struct.new(:size) do
      def file?
        true
      end
    end.new(5)
    requested_length = nil
    limited_file = Object.new
    limited_file.define_singleton_method(:stat) { limited_stat }
    limited_file.define_singleton_method(:read) do |length|
      requested_length = length
      '01234567890'
    end
    stub_singleton_method(File, :open, lambda { |_path, _mode, &block|
      block.call(limited_file)
    }) do
      assert_raises(LibraryError) do
        @store.send(:read_limited_file, tiny, 10, label: 'test file')
      end
    end
    assert_equal 11, requested_length
  end

  def test_import_bundle_propagates_io_errors_during_index_build
    @store.save('profile', 'Alpha', profile_spec)
    bundle_path = File.join(@tmpdir, 'alpha_bundle.json')
    File.write(
      bundle_path,
      JSON.generate(
        'library_version' => '1.0',
        'profiles' => [{ 'name' => 'Alpha', 'spec' => profile_spec.to_h }],
        'assemblies' => []
      )
    )
    blocked = File.join(kind_dir('profile'), 'alpha.json')
    original_open = File.method(:open)
    failing_open = lambda do |path, *args, **kwargs, &block|
      if File.expand_path(path.to_s) == blocked
        raise IOError, "injected index I/O failure for #{path}"
      end

      original_open.call(path, *args, **kwargs, &block)
    end

    stub_singleton_method(File, :open, failing_open) do
      assert_raises(LibraryError) { @store.import_bundle(bundle_path, on_conflict: 'skip') }
    end
    assert_equal 1, @store.list('profile').size
  end

  def test_import_bundle_records_io_failures_in_summary
    bundle_path = File.join(@tmpdir, 'io_bundle.json')
    File.write(
      bundle_path,
      JSON.generate(
        'library_version' => '1.0',
        'profiles' => [
          { 'name' => 'IO One', 'spec' => profile_spec.to_h },
          { 'name' => 'IO Two', 'spec' => profile_spec.to_h }
        ],
        'assemblies' => []
      )
    )
    original_rename = File.method(:rename)
    attempts = 0
    renamer = lambda do |source, destination|
      attempts += 1
      raise Errno::EACCES, "injected rename failure for #{destination}" if attempts == 1

      original_rename.call(source, destination)
    end

    summary = stub_singleton_method(File, :rename, renamer) { @store.import_bundle(bundle_path) }
    assert_equal 1, summary[:imported]
    assert_equal 1, summary[:errors].size
    assert_includes summary[:errors].first, 'Unable to write'
    assert_equal ['IO Two'], @store.list('profile').map { |record| record[:name] }
    assert(Dir.children(kind_dir('profile')).none? { |name| name.end_with?('.tmp') })
  end

  def test_control_characters_in_names_are_rejected_before_strip
    saved = @store.save('profile', 'Rail', profile_spec(width_mm: 40.0))
    ["\0Rail", "Ra\0il", "Rail\0", "Rail\n"].each do |bad_name|
      assert_raises(LibraryError) do
        @store.save('profile', bad_name, profile_spec(width_mm: 99.0))
      end
    end
    assert_equal 1, @store.list('profile').size
    assert_equal 40.0, @store.get('profile', saved[:id])[:spec].width_mm

    bundle_path = File.join(@tmpdir, 'nul_names.json')
    File.write(
      bundle_path,
      JSON.generate(
        'library_version' => '1.0',
        'profiles' => ["\0Rail", "Ra\0il", "Rail\0"].map do |name|
          { 'name' => name, 'spec' => profile_spec(width_mm: 99.0).to_h }
        end,
        'assemblies' => []
      )
    )
    summary = @store.import_bundle(bundle_path, on_conflict: 'overwrite')
    assert_equal 0, summary[:imported]
    assert_equal 0, summary[:overwritten]
    assert_equal 3, summary[:errors].size
    assert_equal 40.0, @store.get('profile', 'Rail')[:spec].width_mm

    derived_bundle = File.join(@tmpdir, 'nul_derived.json')
    bad_assembly = AssemblySpec.preset('simple_railing')
    bad_assembly_hash = bad_assembly.to_h.merge('assembly_name' => "Rail\0")
    File.write(
      derived_bundle,
      JSON.generate(
        'library_version' => '1.0',
        'profiles' => [],
        'assemblies' => [{ 'spec' => bad_assembly_hash }]
      )
    )
    derived_summary = @store.import_bundle(derived_bundle)
    assert_equal 0, derived_summary[:imported]
    assert_equal 1, derived_summary[:errors].size
    assert_empty @store.list('assembly')

    derived_profile_bundle = File.join(@tmpdir, 'nul_profile_derived.json')
    bad_profile_hash = profile_spec(width_mm: 99.0).to_h.merge('profile_name' => "Rail\0")
    File.write(
      derived_profile_bundle,
      JSON.generate(
        'library_version' => '1.0',
        'profiles' => [{ 'spec' => bad_profile_hash }],
        'assemblies' => []
      )
    )
    profile_summary = @store.import_bundle(derived_profile_bundle, on_conflict: 'overwrite')
    assert_equal 0, profile_summary[:imported]
    assert_equal 0, profile_summary[:overwritten]
    assert_equal 1, profile_summary[:errors].size
    assert_equal 40.0, @store.get('profile', 'Rail')[:spec].width_mm
  end

  def test_import_rejects_raw_control_characters_even_with_explicit_names
    bundle_path = File.join(@tmpdir, 'explicit_names.json')
    profile = profile_spec.to_h.merge('profile_name' => "Rail\0")
    assembly = assembly_spec.to_h.merge('assembly_name' => "Rail\0")
    File.write(bundle_path, JSON.generate(
      'library_version' => '1.0',
      'profiles' => [{ 'name' => 'Profile', 'spec' => profile }],
      'assemblies' => [{ 'name' => 'Assembly', 'spec' => assembly }]
    ))

    summary = @store.import_bundle(bundle_path)
    assert_equal 0, summary[:imported]
    assert_equal 2, summary[:errors].size
    assert_match(/profiles\[0\].*control characters/, summary[:errors].first)
    assert_match(/assemblies\[0\].*control characters/, summary[:errors].last)
    assert_empty @store.list('profile')
    assert_empty @store.list('assembly')
  end

  def test_rename_shares_suffix_search_across_truncated_names
    index = @store.send(:empty_index)
    names = index[:names]
    prefix = 'R' * (PresetStore::MAX_NAME_LENGTH - 4)
    probes = 0
    lookup = lambda do |name|
      probes += 1
      names.include?(name)
    end

    stub_singleton_method(names, :key?, lookup) do
      300.times do |i|
        original = prefix + format('%04d', i)
        names[original] = true
        renamed = @store.send(:next_available_name, original, index)
        suffix = " (#{i + 2})"
        assert_equal prefix[0, PresetStore::MAX_NAME_LENGTH - suffix.length] + suffix, renamed
        names[renamed] = true
      end

      # This shorter name joins the same sequence only when the suffix reaches two digits.
      shorter = prefix.chop
      (2..9).each do |number|
        renamed = @store.send(:next_available_name, shorter, index)
        assert_equal "#{shorter} (#{number})", renamed
        names[renamed] = true
      end
      assert_equal "#{shorter.chop} (302)", @store.send(:next_available_name, shorter, index)
    end
    assert_operator probes, :<=, 320
  end

  def test_import_index_updates_for_duplicates_within_same_bundle
    bundle_path = File.join(@tmpdir, 'duplicates.json')
    File.write(
      bundle_path,
      JSON.generate(
        'library_version' => '1.0',
        'profiles' => [
          { 'name' => 'Dup', 'spec' => profile_spec(name: 'Dup', width_mm: 10.0).to_h },
          { 'name' => 'Dup', 'spec' => profile_spec(name: 'Dup', width_mm: 20.0).to_h },
          { 'name' => 'Dup', 'spec' => profile_spec(name: 'Dup', width_mm: 30.0).to_h }
        ],
        'assemblies' => []
      )
    )

    summary = @store.import_bundle(bundle_path, on_conflict: 'rename')
    assert_equal 1, summary[:imported]
    assert_equal 2, summary[:renamed]
    assert_equal ['Dup', 'Dup (2)', 'Dup (3)'],
                 @store.list('profile').map { |record| record[:name] }.sort
    assert_equal 10.0, @store.get('profile', 'Dup')[:spec].width_mm
    assert_equal 20.0, @store.get('profile', 'Dup (2)')[:spec].width_mm
    assert_equal 30.0, @store.get('profile', 'Dup (3)')[:spec].width_mm
  end

  def test_kind_directories_use_profiles_and_assemblies
    @store.save('profile', 'P', profile_spec)
    @store.save('assembly', 'A', assembly_spec)
    assert_equal ['p.json'], Dir.children(File.join(@store.base_dir, 'profiles'))
    assert_equal ['a.json'], Dir.children(File.join(@store.base_dir, 'assemblies'))
    refute Dir.exist?(File.join(@store.base_dir, 'assemblys'))
  end
end
