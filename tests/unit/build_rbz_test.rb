# frozen_string_literal: true

require 'minitest/autorun'
require 'digest'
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
  MAIN_RELATIVE = 'dev_profile_assembly/main.rb'
  TEXT_EXTENSIONS = %w[.rb .html .svg .css .js .json .txt .md].freeze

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
    assert_includes names, MAIN_RELATIVE
    assert names.none? { |name| name.start_with?('src/') }

    expected = source_entries(PROJECT_SRC)
    assert_equal expected.keys.sort, names.sort
    entries.each do |entry|
      source_path = expected.fetch(entry[:name])
      expected_bytes = expected_packaged_bytes(source_path, entry[:name])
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

  def test_text_line_endings_are_normalized_for_cross_platform_parity
    lf_src = copy_src('line-lf')
    crlf_src = copy_src('line-crlf')
    normalize_fixture_line_endings(lf_src, "\n")
    normalize_fixture_line_endings(crlf_src, "\r\n")

    main_path = File.join(crlf_src, MAIN_RELATIVE)
    assert_includes File.binread(main_path), "\r\n"
    pdf_before = File.binread(File.join(crlf_src, PDF_RELATIVE))
    refute_includes pdf_before, "\r\n"

    lf_archive = Packager.build(src_dir: lf_src, output_dir: File.join(@tmpdir, 'out-lf'))
    crlf_archive = Packager.build(
      src_dir: crlf_src, output_dir: File.join(@tmpdir, 'out-crlf-lines')
    )

    lf_bytes = File.binread(lf_archive)
    crlf_bytes = File.binread(crlf_archive)
    assert_equal lf_bytes, crlf_bytes
    assert_equal Digest::SHA256.digest(lf_bytes), Digest::SHA256.digest(crlf_bytes)

    entries = Packager.verify_rbz(crlf_archive)
    entries.each do |entry|
      next unless text_extension?(entry[:name])

      refute_includes entry[:data], "\r\n", "CRLF leaked into #{entry[:name]}"
    end

    pdf = entries.find { |entry| entry[:name] == PDF_RELATIVE }
    assert_equal pdf_before, pdf[:data]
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
    require_statements = [
      "Sketchup.require 'dev_profile_assembly/core/builder.rb'",
      'Sketchup.require "dev_profile_assembly/core/builder.rb"',
      'Sketchup.require %q(dev_profile_assembly/core/builder.rb)',
      '::Sketchup.require %q(dev_profile_assembly/core/builder.rb)',
      'Sketchup.require "dev_profile_assembly/#{name}.rb"',
      '(::Sketchup).require %q(dev_profile_assembly/foo.rb)',
      'Sketchup.require(("dev_profile_assembly/#{name}.rb"))',
      '((Sketchup)).require(((%q(dev_profile_assembly/foo.rb))))'
    ]

    require_statements.each_with_index do |statement, index|
      src = copy_src("require-rb-#{index}")
      main_path = File.join(src, MAIN_RELATIVE)
      File.open(main_path, 'ab') do |file|
        file.write(<<~RUBY)

          module DevName
            module ProfileAssembly
              #{statement}
            end
          end
        RUBY
      end

      error = assert_raises(PreflightError, statement) do
        Packager.build(src_dir: src, output_dir: File.join(@tmpdir, "out-require-#{index}"))
      end
      assert_match(/Sketchup\.require/i, error.message)
      assert_match(/\.rb/, error.message)
    end
  end

  def test_preflight_ignores_commented_sketchup_require_with_rb_extension
    src = copy_src('require-commented')
    main_path = File.join(src, MAIN_RELATIVE)
    File.open(main_path, 'ab') do |file|
      file.write(<<~RUBY)

        # Sketchup.require 'dev_profile_assembly/old.rb'
        # Sketchup.require %q(dev_profile_assembly/legacy.rb)
      RUBY
    end

    archive = Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-commented'))
    assert File.file?(archive)
    refute_empty Packager.verify_rbz(archive)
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

  def test_preflight_ignores_commented_root_registration_markers
    src = copy_src('commented-root-registration')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    File.write(root_path, <<~RUBY)
      # frozen_string_literal: true

      # ex = SketchupExtension.new('Profile Assembly', 'dev_profile_assembly/main')
      # Sketchup.register_extension(ex, true)
      module DevName
        module ProfileAssembly
        end
      end
    RUBY

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-commented-root'))
    end
    assert_match(/SketchupExtension/, error.message)
  end

  def test_preflight_rejects_root_with_non_registration_logic
    src = copy_src('root-logic')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    File.open(root_path, 'ab') do |file|
      file.write("\n# comment is ignored\nFile.read(File.join(__dir__, 'x'))\n")
    end

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-root-logic'))
    end
    assert_match(/non-registration/i, error.message)
  end

  def test_preflight_rejects_root_support_path_with_rb_extension
    src = copy_src('root-rb-support')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    content = File.read(root_path)
    updated = content.sub("'dev_profile_assembly/main'", "'dev_profile_assembly/main.rb'")
    refute_equal content, updated
    File.write(root_path, updated)

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-root-rb'))
    end
    assert_match(/support path must omit \.rb/i, error.message)
  end

  def test_preflight_rejects_root_support_path_missing_from_src
    src = copy_src('root-missing-support')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    content = File.read(root_path)
    updated = content.sub("'dev_profile_assembly/main'", "'dev_profile_assembly/missing'")
    refute_equal content, updated
    File.write(root_path, updated)

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-root-missing'))
    end
    assert_match(/support path not found in src/i, error.message)
  end

  def test_preflight_rejects_metadata_assignment_on_non_extension_object
    root_sources = [
      <<~RUBY,
        # frozen_string_literal: true

        module DevName
          module ProfileAssembly
            ex = SketchupExtension.new('Profile Assembly', 'dev_profile_assembly/main')
            ex.version = '0.1.0'
            Sketchup.active_model.name = 'DevName'
            Sketchup.register_extension(ex, true)
          end
        end
      RUBY
      <<~RUBY
        # frozen_string_literal: true

        module DevName
          module ProfileAssembly
            ex = SketchupExtension.new('Profile Assembly', 'dev_profile_assembly/main')
            ex.version = '0.1.0'
            ex.unsupported_attribute = 'value'
            Sketchup.register_extension(ex, true)
          end
        end
      RUBY
    ]

    root_sources.each_with_index do |root_source, index|
      src = copy_src("metadata-bind-#{index}")
      File.write(File.join(src, 'dev_profile_assembly.rb'), root_source)

      error = assert_raises(PreflightError) do
        Packager.build(src_dir: src, output_dir: File.join(@tmpdir, "out-bind-#{index}"))
      end
      assert_match(/non-registration/i, error.message)
    end
  end

  def test_preflight_rejects_register_extension_with_non_extension_argument
    src = copy_src('register-nil')
    File.write(
      File.join(src, 'dev_profile_assembly.rb'),
      <<~RUBY
        # frozen_string_literal: true

        module DevName
          module ProfileAssembly
            ex = SketchupExtension.new('Profile Assembly', 'dev_profile_assembly/main')
            ex.version = '0.1.0'
            Sketchup.register_extension(nil, true)
          end
        end
      RUBY
    )

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-register-nil'))
    end
    assert_match(/SketchupExtension/i, error.message)
  end

  def test_extract_version_ignores_commented_version_before_actual_assignment
    src = copy_src('commented-version')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    lines = File.read(root_path).lines
    index = lines.index { |line| line.include?('SketchupExtension.new') }
    refute_nil index
    lines.insert(index + 1, "      # ex.version = '9.9.9'\n")
    File.write(root_path, lines.join)

    archive = Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-comment-version'))
    assert_equal 'dev_profile_assembly-v0.1.0.rbz', File.basename(archive)
  end

  def test_preflight_rejects_missing_root_version
    src = copy_src('missing-version')
    root_path = File.join(src, 'dev_profile_assembly.rb')
    content = File.read(root_path)
    updated = content.gsub(/^\s*ex\.version.*\r?\n/, '')
    refute_equal content, updated
    File.write(root_path, updated)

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

  def test_preflight_rejects_separate_declarations_outside_namespace
    bad_sources = [
      'module DevName; module ::ProfileAssembly; class Leak; end; end; end',
      'module DevName::ProfileAssembly; class ::Leak; end; end',
      'module DevName::ProfileAssembly; module Inner; module ::Global::Leak; end; end; end',
      <<~RUBY,
        module DevName
          module ProfileAssembly
          end
        end
        class Leak; end
      RUBY
      <<~RUBY
        module DevName
          class Leak; end
          module ProfileAssembly
          end
        end
      RUBY
    ]

    bad_sources.each_with_index do |source, index|
      src = copy_src("leak-namespace-#{index}")
      bad_file = File.join(src, 'dev_profile_assembly', 'core', 'leak.rb')
      File.write(bad_file, source)

      error = assert_raises(PreflightError, source) do
        Packager.build(src_dir: src, output_dir: File.join(@tmpdir, "out-leak-#{index}"))
      end
      assert_match(/DevName::ProfileAssembly/, error.message)
    end
  end

  def test_preflight_rejects_leak_in_module_devname_rescue_else_ensure
    bad_sources = [
      <<~RUBY,
        module DevName
          module ProfileAssembly
          end
        rescue StandardError
          class Leak; end
        end
      RUBY
      <<~RUBY,
        module DevName
          module ProfileAssembly
          end
        rescue StandardError
          # noop
        else
          class LeakElse; end
        end
      RUBY
      <<~RUBY
        module DevName
          module ProfileAssembly
          end
        ensure
          class LeakEnsure; end
        end
      RUBY
    ]

    bad_sources.each_with_index do |source, index|
      src = copy_src("bodystmt-leak-#{index}")
      bad_file = File.join(src, 'dev_profile_assembly', 'core', 'leak.rb')
      File.write(bad_file, source)

      error = assert_raises(PreflightError) do
        Packager.build(src_dir: src, output_dir: File.join(@tmpdir, "out-bodystmt-#{index}"))
      end
      assert_match(/DevName::ProfileAssembly/, error.message)
    end
  end

  def test_preflight_rejects_file_outside_expected_zip_layout
    src = copy_src('bad-layout')
    File.write(File.join(src, 'stray.rb'), "# frozen_string_literal: true\n")

    assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-layout'))
    end
  end

  def test_preflight_rejects_missing_main_entry_point
    root_only = File.join(@tmpdir, 'src-root-only')
    FileUtils.mkdir_p(root_only)
    FileUtils.cp(
      File.join(PROJECT_SRC, 'dev_profile_assembly.rb'),
      File.join(root_only, 'dev_profile_assembly.rb')
    )

    error = assert_raises(PreflightError) do
      Packager.build(src_dir: root_only, output_dir: File.join(@tmpdir, 'out-main-empty'))
    end
    assert_match(/main\.rb|support entry/i, error.message)

    src = copy_src('missing-main')
    File.delete(File.join(src, MAIN_RELATIVE))
    error = assert_raises(PreflightError) do
      Packager.build(src_dir: src, output_dir: File.join(@tmpdir, 'out-main-missing'))
    end
    assert_match(/main\.rb|support entry/i, error.message)
  end

  def test_preflight_rejects_forbidden_development_files
    forbidden_paths = [
      'dev_profile_assembly/.DS_Store',
      'dev_profile_assembly/assets/Thumbs.db',
      'dev_profile_assembly/Assets/Thumbs.DB',
      'dev_profile_assembly/debug.log',
      'dev_profile_assembly/core/old.bak',
      'dev_profile_assembly/stale.rbz',
      'dev_profile_assembly/tests/dummy.txt',
      'dev_profile_assembly/Tests/dummy.txt',
      'dev_profile_assembly/.tmp/scratch.txt',
      'dev_profile_assembly/.TMP/scratch.txt',
      'dev_profile_assembly/.git/config',
      'dev_profile_assembly/.GIT/config'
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
    local_offset = first_entry_local_offset(bytes)
    original_crc = bytes.byteslice(local_offset + 14, 4).unpack1('V')
    corrupted_crc = original_crc ^ 0xFFFFFFFF

    bytes[local_offset + 14, 4] = [corrupted_crc].pack('V')
    bytes[central_offset + 16, 4] = [corrupted_crc].pack('V')

    corrupted_path = File.join(@tmpdir, 'corrupted-crc.rbz')
    File.binwrite(corrupted_path, bytes)

    error = assert_raises(VerificationError) { Packager.verify_rbz(corrupted_path) }
    assert_match(/CRC32 mismatch/i, error.message)
  end

  def test_verify_rejects_corrupted_compressed_payload
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    bytes = File.binread(archive).b
    local_offset = first_entry_local_offset(bytes)
    name_length = bytes.byteslice(local_offset + 26, 2).unpack1('v')
    payload_offset = local_offset + 30 + name_length
    bytes.setbyte(payload_offset, bytes.getbyte(payload_offset) ^ 0xFF)

    corrupted_path = File.join(@tmpdir, 'corrupted-payload.rbz')
    File.binwrite(corrupted_path, bytes)

    assert_raises(VerificationError) { Packager.verify_rbz(corrupted_path) }
  end

  def test_verify_rejects_corrupted_uncompressed_size_in_both_headers
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    bytes = File.binread(archive).b
    central_offset = central_directory_offset(bytes)
    local_offset = first_entry_local_offset(bytes)
    original_size = bytes.byteslice(local_offset + 22, 4).unpack1('V')
    corrupted_size = original_size + 1

    bytes[local_offset + 22, 4] = [corrupted_size].pack('V')
    bytes[central_offset + 24, 4] = [corrupted_size].pack('V')

    corrupted_path = File.join(@tmpdir, 'corrupted-usize.rbz')
    File.binwrite(corrupted_path, bytes)

    error = assert_raises(VerificationError) { Packager.verify_rbz(corrupted_path) }
    assert_match(/Uncompressed size mismatch/i, error.message)
  end

  def test_verify_rejects_truncated_archive
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    bytes = File.binread(archive)
    truncated_path = File.join(@tmpdir, 'truncated.rbz')
    File.binwrite(truncated_path, bytes.byteslice(0, bytes.bytesize - 10))

    assert_raises(VerificationError) { Packager.verify_rbz(truncated_path) }
  end

  def test_verify_rejects_trailing_bytes_after_eocd
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    trailing_path = File.join(@tmpdir, 'trailing.rbz')
    File.binwrite(trailing_path, File.binread(archive) + 'TRAILING')

    assert_raises(VerificationError) { Packager.verify_rbz(trailing_path) }
  end

  def test_verify_rejects_unsupported_or_missing_utf8_flags
    archive = Packager.build(src_dir: PROJECT_SRC, output_dir: @tmpdir)
    original = File.binread(archive).b
    central_offset = central_directory_offset(original)
    local_offset = first_entry_local_offset(original)

    [0x0001, 0x0000].each do |flags|
      bytes = original.dup
      bytes[local_offset + 6, 2] = [flags].pack('v')
      bytes[central_offset + 8, 2] = [flags].pack('v')
      path = File.join(@tmpdir, "flags-#{flags}.rbz")
      File.binwrite(path, bytes)

      error = assert_raises(VerificationError) { Packager.verify_rbz(path) }
      assert_match(/Unsupported ZIP flags/i, error.message)
    end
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

  def test_verify_rejects_leading_slash_entry
    archive_path = File.join(@tmpdir, 'leading-slash.rbz')
    File.binwrite(
      archive_path,
      raw_zip_bytes(
        [
          ['/dev_profile_assembly.rb', "module DevName; end\n"],
          [MAIN_RELATIVE, "module DevName; end\n"]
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

  def test_verify_rejects_case_insensitive_duplicate_entries
    archive_path = File.join(@tmpdir, 'duplicate-case.rbz')
    File.binwrite(
      archive_path,
      raw_zip_bytes(
        [
          ['dev_profile_assembly.rb', "module DevName; end\n"],
          [MAIN_RELATIVE, "module DevName; end\n"],
          ['dev_profile_assembly/MAIN.rb', "module DevName; end\n"]
        ]
      )
    )

    error = assert_raises(VerificationError) { Packager.verify_rbz(archive_path) }
    assert_match(/Duplicate ZIP entry \(case-insensitive\)/i, error.message)
  end

  def test_build_archive_rejects_case_insensitive_duplicate_names
    error = assert_raises(PreflightError) do
      Packager.build_archive(
        [
          { name: MAIN_RELATIVE, data: "module DevName; end\n" },
          { name: 'dev_profile_assembly/MAIN.rb', data: "module DevName; end\n" }
        ]
      )
    end
    assert_match(/Duplicate ZIP entry \(case-insensitive\)/i, error.message)
  end

  def test_verify_rejects_archive_missing_main_entry
    archive_path = File.join(@tmpdir, 'missing-main.rbz')
    File.binwrite(
      archive_path,
      raw_zip_bytes(
        [
          ['dev_profile_assembly.rb', "module DevName; end\n"],
          ['dev_profile_assembly/core/builder.rb', "module DevName; end\n"]
        ]
      )
    )

    error = assert_raises(VerificationError) { Packager.verify_rbz(archive_path) }
    assert_match(/main\.rb|support entry/i, error.message)
  end

  def test_verify_accepts_main_rbe_entry_point
    archive_path = File.join(@tmpdir, 'main-rbe.rbz')
    File.binwrite(
      archive_path,
      raw_zip_bytes(
        [
          ['dev_profile_assembly.rb', "module DevName; end\n"],
          ['dev_profile_assembly/main.rbe', 'encrypted']
        ]
      )
    )

    entries = Packager.verify_rbz(archive_path)
    assert_includes entries.map { |entry| entry[:name] }, 'dev_profile_assembly/main.rbe'
  end

  def test_atomic_build_preserves_existing_target_when_rename_fails
    out = File.join(@tmpdir, 'atomic')
    target = Packager.build(src_dir: PROJECT_SRC, output_dir: out)
    original = File.binread(target)

    with_failing_file_rename(Errno::EACCES.new('injected rename failure')) do
      error = assert_raises(Errno::EACCES) do
        Packager.build(src_dir: PROJECT_SRC, output_dir: out)
      end
      assert_match(/injected rename failure/i, error.message)
    end

    assert_equal original, File.binread(target)
    assert_equal ['dev_profile_assembly-v0.1.0.rbz'], Dir.children(out)
  end

  private

  def with_failing_file_rename(error)
    singleton = File.singleton_class
    alias_name = :__rbz_original_rename
    singleton.send(:alias_method, alias_name, :rename)
    singleton.send(:define_method, :rename) { |*_args| raise error }
    yield
  ensure
    singleton.send(:alias_method, :rename, alias_name)
    singleton.send(:remove_method, alias_name)
  end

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

  def expected_packaged_bytes(source_path, zip_name)
    raw = File.binread(source_path)
    return raw unless text_extension?(zip_name)

    raw.gsub("\r\n", "\n")
  end

  def text_extension?(name)
    TEXT_EXTENSIONS.include?(File.extname(name).downcase)
  end

  def text_files(src_dir)
    root = Pathname.new(File.expand_path(src_dir))
    Dir.glob(File.join(root.to_s, '**', '*')).select do |path|
      File.file?(path) && text_extension?(path)
    end
  end

  def normalize_fixture_line_endings(src_dir, newline)
    text_files(src_dir).each do |path|
      data = File.binread(path).gsub("\r\n", "\n")
      File.binwrite(path, newline == "\n" ? data : data.gsub("\n", newline))
    end
  end

  def central_directory_offset(bytes)
    eocd = bytes.byteslice(bytes.bytesize - 22, 22).unpack('VvvvvVVv')
    eocd[6]
  end

  def first_entry_local_offset(bytes)
    central_offset = central_directory_offset(bytes)
    bytes.byteslice(central_offset + 42, 4).unpack1('V')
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
