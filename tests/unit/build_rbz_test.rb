# frozen_string_literal: true

require 'minitest/autorun'
require 'fileutils'
require 'pathname'
require 'set'
require 'tmpdir'
require 'zlib'

require File.expand_path('../../scripts/build_rbz.rb', __dir__)

class BuildRbzTest < Minitest::Test
  Release = DevName::ProfileAssembly::Release
  Packager = Release::RbzPackager
  PreflightError = Release::PreflightError
  VerificationError = Release::VerificationError

  PROJECT_ROOT = File.expand_path('../..', __dir__)
  PROJECT_SRC = File.join(PROJECT_ROOT, 'src').freeze
  PDF_RELATIVE = 'dev_profile_assembly/assets/icons/profile_assembly.pdf'

  def setup
    @tmpdir = Dir.mktmpdir('build-rbz-test')
  end

  def teardown
    FileUtils.rm_rf(@tmpdir) if @tmpdir && Dir.exist?(@tmpdir)
  end

  def test_packages_real_src_and_round_trips_every_file
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)

    assert_equal File.join(@tmpdir, 'dev_profile_assembly-v0.1.0.rbz'), archive
    assert File.file?(archive)

    entries = Packager.verify_rbz(archive)
    names = entries.map { |entry| entry[:name] }
    assert_equal names.uniq, names
    assert_includes names, 'dev_profile_assembly.rb'
    assert names.none? { |name| name.start_with?('src/') }

    expected = source_entries(PROJECT_SRC)
    assert_equal expected.keys.sort, names.sort
    entries.each do |entry|
      source_path = expected.fetch(entry[:name])
      expected_bytes = File.binread(source_path)
      assert_equal expected_bytes, entry[:data], "Byte mismatch for #{entry[:name]}"
      assert_equal Zlib.crc32(expected_bytes), entry[:crc32]
      assert_equal expected_bytes.bytesize, entry[:uncompressed_size]
    end

    root = entries.find { |entry| entry[:name] == 'dev_profile_assembly.rb' }
    assert_includes root[:data], 'SketchupExtension.new'
    assert_includes root[:data], 'Sketchup.register_extension'

    pdf = entries.find { |entry| entry[:name] == PDF_RELATIVE }
    refute_nil pdf
    pdf_bytes = File.binread(File.join(PROJECT_SRC, PDF_RELATIVE))
    assert_equal pdf_bytes, pdf[:data]
    assert pdf[:data].start_with?('%PDF-')
    assert pdf[:data].end_with?("%%EOF\n")
    refute_includes pdf[:data], "\r\n"

    assert_equal ['dev_profile_assembly-v0.1.0.rbz'], Dir.children(@tmpdir)
  end

  def test_build_output_is_deterministic
    first_dir = File.join(@tmpdir, 'first')
    second_dir = File.join(@tmpdir, 'second')

    first = Packager.build(src_dir: PROJECT_SRC, output_dir: first_dir)
    second = Packager.build(src_dir: PROJECT_SRC, output_dir: second_dir)

    assert_equal File.binread(first), File.binread(second)
  end

  def test_explicit_version_overrides_root_version
    archive = Packager.build(
      src_dir: PROJECT_SRC, output_dir: @tmpdir, version: '2.5.0-rc1'
    )

    assert_equal 'dev_profile_assembly-v2.5.0-rc1.rbz', File.basename(archive)
    assert File.file?(archive)
    refute_empty Packager.verify_rbz(archive)
  end

  def test_rejects_invalid_explicit_version
    error = assert_raises(PreflightError) do
      Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir, version: '../evil')
    end
    assert_match(/version/i, error.message)
    refute Dir.exist?(@tmpdir) && !Dir.children(@tmpdir).empty?
  end

  def test_preflight_rejects_pdf_with_crlf
    src = copy_src('crlf')
    pdf_path = File.join(src, PDF_RELATIVE)
    File.binwrite(pdf_path, File.binread(pdf_path).gsub("\n", "\r\n"))
    out = File.join(@tmpdir, 'out-crlf')

    error = assert_raises(PreflightError) { Packager.build(src_dir: src, output_dir: out) }
    assert_match(/CRLF/i, error.message)
    refute Dir.exist?(out) && !Dir.children(out).empty?
  end

  def test_preflight_rejects_invalid_pdf_markers
    bad_contents = [
      'not a pdf at all',
      "%PDF-1.4\n%%EOF\r\n",
      "%PDF-1.4\ntrailing without eof\n"
    ]

    bad_contents.each_with_index do |content, index|
      src = copy_src("pdf-#{index}")
      File.binwrite(File.join(src, PDF_RELATIVE), content)

      assert_raises(PreflightError, "Expected rejection for PDF case #{index}") do
        Packager.build(src_dir: src, output_dir: File.join(@tmpdir, "out-pdf-#{index}"))
      end
    end
  end

  def test_preflight_rejects_sketchup_require_with_rb_extension
    src = copy_src('require-rb')
    main_path = File.join(src, 'dev_profile_assembly', 'main.rb')
    File.open(main_path, 'ab') do |file|
      file.write("\nSketchup.require 'dev_profile_assembly/core/builder.rb'\n")
    end

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-require'))
    end
    assert_match(/Sketchup\.require/i, error.message)
    assert_match(/\.rb/, error.message)
  end

  def test_preflight_rejects_root_without_sketchup_extension_registration
    src = copy_src('no-root-registration')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    File.write(root_path, <<~RUBY)
      # frozen_string_literal: true

      module DevName
        module ProfileAssembly
        end
      end
    RUBY

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-root'))
    end
    assert_match(/SketchupExtension/, error.message)
  end

  def test_preflight_rejects_root_with_non_registration_logic
    src = copy_src('root-logic')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    File.open(root_path, 'ab') do |file|
      file.write("\n# model.start_operation('Bad', true)\nmodel.start_operation('Bad', true)\n")
    end

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-root-logic'))
    end
    assert_match(/non-registration/i, error.message)
  end

  def test_preflight_rejects_missing_root_version
    src = copy_src('missing-version')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    File.write(
      root_path,
      File.read(root_path).sub(/\.version\s*=\s*['"][^'"]+['"]/, '# version removed')
    )

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-version'))
    end
    assert_match(/version/i, error.message)
  end

  def test_preflight_rejects_ruby_file_outside_namespace
    src = copy_src('bad-namespace')
    bad_file = File.join(src, 'dev_profile_assembly', 'core', 'bad.rb')
    File.write(bad_file, "# frozen_string_literal: true\n\nclass BadThing; end\n")

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-namespace'))
    end
    assert_match(/DevName::ProfileAssembly/, error.message)
  end

  def test_preflight_rejects_file_outside_expected_zip_layout
    src = copy_src('bad-layout')
    File.write(File.join(src, 'stray.rb'), "# frozen_string_literal: true\n")

    assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-layout'))
    end
  end

  def test_preflight_rejects_forbidden_development_files
    forbidden_paths = [
      'dev_profile_assembly/.DS_Store',
      'dev_profile_assembly/assets/Thumbs.db',
      'dev_profile_assembly/debug.log',
      'dev_profile_assembly/core/old.bak',
      'dev_profile_assembly/stale.rbz',
      'dev_profile_assembly/tests/dummy.txt',
      'dev_profile_assembly/.tmp/scratch.txt',
      'dev_profile_assembly/.git/config'
    ]

    forbidden_paths.each_with_index do |relative_path, index|
      src = copy_src("forbidden-#{index}")
      leaked_path = File.join(src, relative_path)
      FileUtils.mkdir_p(File.dirname(leaked_path))
      File.binwrite(leaked_path, 'leaked')

      out = File.join(@tmpdir, "out-forbidden-#{index}")
      error = assert_raises(PreflightError, "Expected rejection for #{relative_path}") do
        Packager.build(src_dir: src, output_dir: out)
      end
      assert_match(/Forbidden/i, error.message)
      refute Dir.exist?(out) && !Dir.children(out).empty?
    end
  end

  def test_verify_rejects_corrupted_crc32
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    bytes = File.binread(archive).b
    central_offset = central_directory_offset(bytes)
    original_crc = bytes.byteslice(14, 4).unpack1('V')
    corrupted_crc = original_crc ^ 0xFFFFFFFF

    bytes[14, 4] = [corrupted_crc].pack('V')
    bytes[central_offset + 16, 4] = [corrupted_crc].pack('V')

    corrupted_path = File.join(@tmpdir, 'corrupted-crc.rbz')
    File.binwrite(corrupted_path, bytes)

    error = assert_raises(VerificationError) { Packager.verify_rbz(corrupted_path) }
    assert_match(/CRC32 mismatch/i, error.message)
  end

  def test_verify_rejects_corrupted_compressed_payload
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    bytes = File.binread(archive).b
    name_length = bytes.byteslice(26, 2).unpack1('v')
    payload_offset = 30 + name_length
    bytes.setbyte(payload_offset, bytes.getbyte(payload_offset) ^ 0xFF)

    corrupted_path = File.join(@tmpdir, 'corrupted-payload.rbz')
    File.binwrite(corrupted_path, bytes)

    assert_raises(VerificationError) { Packager.verify_rbz(corrupted_path) }
  end

  def test_verify_rejects_truncated_archive
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    bytes = File.binread(archive)
    truncated_path = File.join(@tmpdir, 'truncated.rbz')
    File.binwrite(truncated_path, bytes.byteslice(0, bytes.bytesize - 10))

    assert_raises(VerificationError) { Packager.verify_rbz(truncated_path) }
  end

  def test_verify_rejects_path_traversal_entry
    archive_path = File.join(@tmpdir, 'traversal.rbz')
    File.binwrite(
      archive_path,
      raw_zip_bytes(
        [
          ['dev_profile_assembly.rb', "module DevName; end\n"],
          ['dev_profile_assembly/../evil.rb', "puts 'evil'\n"]
        ]
      )
    )

    error = assert_raises(VerificationError) { Packager.verify_rbz(archive_path) }
    assert_match(/Unsafe ZIP entry path/i, error.message)
  end

  def test_verify_rejects_duplicate_entries
    archive_path = File.join(@tmpdir, 'duplicate.rbz')
    File.binwrite(
      archive_path,
      raw_zip_bytes(
        [
          ['dev_profile_assembly.rb', "module DevName; end\n"],
          ['dev_profile_assembly.rb', "module DevName; end\n"]
        ]
      )
    )

    error = assert_raises(VerificationError) { Packager.verify_rbz(archive_path) }
    assert_match(/Duplicate ZIP entry/i, error.message)
  end

  private

  def copy_src(name)
    destination = File.join(@tmpdir, "src-#{name}")
    FileUtils.cp_r(PROJECT_SRC, destination)
    destination
  end

  def source_entries(src_dir)
    root = Pathname.new(File.expand_path(src_dir))
    files = Dir.glob(File.join(root.to_s, '**', '*')).select { |path| File.file?(path) }
    files.each_with_object({}) do |path, map|
      rel = Pathname.new(path).relative_path_from(root).to_s.tr('\\', '/')
      map[rel] = path
    end
  end

  def central_directory_offset(bytes)
    eocd = bytes.byteslice(bytes.bytesize - 22, 22).unpack('VvvvvVVv')
    eocd[6]
  end

  def raw_zip_bytes(entries)
    local = String.new(encoding: Encoding::BINARY)
    central = String.new(encoding: Encoding::BINARY)

    entries.each do |name, data|
      payload = data.to_s.b
      deflater = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
      compressed = deflater.deflate(payload, Zlib::FINISH)
      deflater.close
      crc = Zlib.crc32(payload)
      name_bytes = name.b
      offset = local.bytesize

      local << [0x04034b50, 20, 0x0800, 8, 0, 0x5821, crc, compressed.bytesize,
                payload.bytesize, name_bytes.bytesize, 0].pack('VvvvvvVVVvv')
      local << name_bytes << compressed

      central << [0x02014b50, 20, 20, 0x0800, 8, 0, 0x5821, crc,
                  compressed.bytesize, payload.bytesize, name_bytes.bytesize,
                  0, 0, 0, 0, 0, offset].pack('VvvvvvvVVVvvvvvVV')
      central << name_bytes
    end

    cd_offset = local.bytesize
    local << central
    local << [0x06054b50, 0, 0, entries.size, entries.size,
              central.bytesize, cd_offset, 0].pack('VvvvvVVv')
    local
  end
end
