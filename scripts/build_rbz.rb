# frozen_string_literal: true

require 'fileutils'
require 'pathname'
require 'set'
require 'zlib'

module DevName
  module ProfileAssembly
    module Release
      # Base error for release packaging failures.
      class RbzError < StandardError; end

      # Raised when source tree violates Extension Warehouse / packaging rules.
      class PreflightError < RbzError; end

      # Raised when generated archive fails structural or CRC verification.
      class VerificationError < RbzError; end

      # Pure-Ruby ZIP (.rbz) packager built only on the Ruby standard library.
      class RbzPackager
        ROOT_FILE = 'dev_profile_assembly.rb'
        SUPPORT_DIR = 'dev_profile_assembly'
        OUTPUT_TEMPLATE = 'dev_profile_assembly-v%<version>s.rbz'

        ZIP_VERSION = 20
        UTF8_FLAG = 0x0800
        DEFLATE_METHOD = 8
        LOCAL_FILE_HEADER_SIG = 0x04034b50
        CENTRAL_DIR_HEADER_SIG = 0x02014b50
        END_OF_CENTRAL_DIR_SIG = 0x06054b50
        LOCAL_HEADER_SIZE = 30
        CENTRAL_HEADER_SIZE = 46
        EOCD_MIN_SIZE = 22
        MAX_COMMENT_SIZE = 65_535
        MAX_UINT16 = 0xFFFF
        MAX_UINT32 = 0xFFFFFFFF

        # Deterministic DOS timestamp: 2026-01-01 00:00:00.
        DOS_TIME = 0
        DOS_DATE = ((2026 - 1980) << 9) | (1 << 5) | 1

        FORBIDDEN_PATH_SEGMENTS = %w[.git .tmp tests].freeze
        FORBIDDEN_BASENAMES = %w[.DS_Store Thumbs.db].freeze
        FORBIDDEN_EXTENSIONS = %w[.log .bak .rbz].freeze
        FORBIDDEN_ROOT_TOKENS = %w[
          Sketchup.require add_face start_operation add_group HtmlDialog WebDialog
        ].freeze

        VERSION_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9._+-]*\z/

        class << self
          # Package src_dir into <output_dir>/dev_profile_assembly-v<version>.rbz.
          # Returns the absolute path of the verified archive.
          def build(src_dir:, output_dir:, version: nil)
            entries = collect_and_audit_entries(src_dir)
            resolved_version = resolve_version(entries, version)
            output_path = File.expand_path(
              format(OUTPUT_TEMPLATE, version: resolved_version), output_dir
            )
            archive = build_archive(entries)
            write_atomic(output_path, archive) do |temp_path|
              verify_rbz(temp_path)
            end
            output_path
          end

          # Read back and fully verify a .rbz archive. Returns entry hashes with
          # decompressed :data, :crc32, :uncompressed_size, and :name.
          def verify_rbz(rbz_path)
            path = File.expand_path(rbz_path)
            raise VerificationError, "Archive not found: #{path}" unless File.file?(path)

            bytes = File.binread(path).b
            eocd_offset = find_eocd_offset(bytes)
            raise VerificationError, 'End of Central Directory record not found' unless eocd_offset

            eocd = parse_eocd(bytes, eocd_offset)
            entry_count = eocd[:entry_count]
            cd_offset = eocd[:cd_offset]
            cd_size = eocd[:cd_size]
            cd_end = cd_offset + cd_size

            if cd_offset.negative? || cd_size.negative? || cd_end > eocd_offset
              raise VerificationError, 'Central Directory bounds are invalid'
            end
            unless cd_end == eocd_offset
              raise VerificationError, 'Central Directory must end at EOCD record'
            end

            entries = []
            seen_names = Set.new
            local_ranges = []
            position = cd_offset

            entry_count.times do
              central = parse_central_header(bytes, position, cd_end)
              position += CENTRAL_HEADER_SIZE + central[:name_len] +
                          central[:extra_len] + central[:comment_len]

              if position > cd_end
                raise VerificationError, 'Central Directory entry overruns directory bounds'
              end

              name = decode_entry_name(central[:name_bytes])
              validate_entry_name!(name)
              raise VerificationError, "Duplicate ZIP entry: #{name}" unless seen_names.add?(name)

              local = parse_local_entry(bytes, central, name, cd_offset)
              data = decompress_entry(central, local, bytes, name)
              verify_entry_data!(central, data, name)

              range = [local[:local_offset], local[:payload_end]]
              if local_ranges.any? { |other| ranges_overlap?(range, other) }
                raise VerificationError, "Overlapping local entries at #{name}"
              end
              local_ranges << range

              entries << {
                name: name,
                data: data,
                crc32: central[:crc],
                uncompressed_size: central[:uncompressed_size],
                compressed_size: central[:compressed_size],
                local_header_offset: central[:local_offset]
              }
            end

            unless position == cd_end
              raise VerificationError, 'Central Directory size does not match entry count'
            end
            unless seen_names.include?(ROOT_FILE)
              raise VerificationError, "Archive is missing root #{ROOT_FILE}"
            end

            entries
          end

          # Build raw ZIP bytes from an array of { name:, data: } entries.
          def build_archive(entries)
            raise PreflightError, 'No entries to package' if entries.empty?
            raise PreflightError, 'Too many entries for ZIP format' if entries.size > MAX_UINT16

            local_data = String.new(encoding: Encoding::BINARY)
            central_data = String.new(encoding: Encoding::BINARY)

            entries.each do |entry|
              name = entry[:name].to_s
              validate_entry_name!(name)
              payload = entry[:data].to_s.b
              compressed = raw_deflate(payload)
              crc = Zlib.crc32(payload)
              name_bytes = name.encode(Encoding::UTF_8).b
              local_offset = local_data.bytesize

              local_data << pack_local_header(
                crc, compressed.bytesize, payload.bytesize, name_bytes.bytesize
              )
              local_data << name_bytes << compressed

              central_data << pack_central_header(
                crc, compressed.bytesize, payload.bytesize,
                name_bytes.bytesize, local_offset
              )
              central_data << name_bytes
            end

            cd_offset = local_data.bytesize
            cd_size = central_data.bytesize
            unless cd_offset <= MAX_UINT32 && cd_size <= MAX_UINT32
              raise PreflightError, 'Archive exceeds ZIP32 size limits'
            end

            local_data << central_data
            local_data << pack_eocd(entries.size, cd_size, cd_offset)
            local_data
          end

          private

          def collect_and_audit_entries(src_dir)
            root = File.expand_path(src_dir)
            raise PreflightError, "Source directory not found: #{root}" unless Dir.exist?(root)

            files = []
            walk_files(root, files)

            entries = files.map do |file|
              rel = Pathname.new(file).relative_path_from(Pathname.new(root)).to_s.tr('\\', '/')
              validate_source_path!(rel)
              zip_name = map_entry_name(rel)
              { name: zip_name, data: File.binread(file), source_rel: rel }
            end

            root_entry = entries.find { |entry| entry[:name] == ROOT_FILE }
            if root_entry.nil?
              raise PreflightError, "Missing root file src/#{ROOT_FILE}"
            end

            audit_root_entry!(root_entry)
            entries.each do |entry|
              audit_ruby_entry!(entry) if entry[:name].end_with?('.rb')
              audit_pdf_entry!(entry) if entry[:name].downcase.end_with?('.pdf')
            end

            entries.sort_by { |entry| [entry[:name] == ROOT_FILE ? 0 : 1, entry[:name]] }
          end

          def walk_files(dir, collected)
            Dir.children(dir).sort.each do |child|
              path = File.join(dir, child)
              if File.directory?(path)
                walk_files(path, collected)
              elsif File.file?(path)
                collected << path
              end
            end
          end

          def validate_source_path!(rel)
            segments = rel.split('/')
            if segments.any? { |segment| FORBIDDEN_PATH_SEGMENTS.include?(segment) }
              raise PreflightError, "Forbidden development path in src/: #{rel}"
            end

            basename = File.basename(rel)
            if FORBIDDEN_BASENAMES.any? { |name| name.casecmp?(basename) }
              raise PreflightError, "Forbidden development file in src/: #{rel}"
            end

            ext = File.extname(basename).downcase
            if FORBIDDEN_EXTENSIONS.include?(ext)
              raise PreflightError, "Forbidden file extension in src/: #{rel}"
            end
          end

          def map_entry_name(rel)
            return ROOT_FILE if rel == ROOT_FILE
            return rel if rel.start_with?("#{SUPPORT_DIR}/")

            raise PreflightError,
                  "Unexpected file outside #{SUPPORT_DIR}/: #{rel}"
          end

          def audit_root_entry!(entry)
            source = utf8_source(entry)
            unless source.include?('SketchupExtension.new') &&
                   source.include?('Sketchup.register_extension')
              raise PreflightError,
                    "Root #{ROOT_FILE} must register a SketchupExtension"
            end

            forbidden = FORBIDDEN_ROOT_TOKENS.find { |token| source.include?(token) }
            raise PreflightError, "Root #{ROOT_FILE} contains non-registration logic: #{forbidden}" if forbidden
            raise PreflightError, "Root #{ROOT_FILE} contains UI logic" if source.match?(/\bUI::/)
          end

          def audit_ruby_entry!(entry)
            source = utf8_source(entry)
            namespaced = if source.match?(/\bmodule\s+DevName::ProfileAssembly\b/)
                           true
                         else
                           source.match?(/\bmodule\s+DevName\b/) &&
                             source.match?(/\bmodule\s+ProfileAssembly\b/)
                         end
            unless namespaced
              raise PreflightError,
                    "#{entry[:name]} must be wrapped in module DevName::ProfileAssembly"
            end

            if source.match?(/Sketchup\.require\s*\(?\s*['"][^'"]*\.rb['"]/)
              raise PreflightError,
                    "#{entry[:name]} uses Sketchup.require with a .rb extension"
            end
          end

          def audit_pdf_entry!(entry)
            data = entry[:data]
            unless data.start_with?('%PDF-')
              raise PreflightError, "Invalid PDF header: #{entry[:name]}"
            end
            if data.include?("\r\n")
              raise PreflightError, "CRLF line endings detected in PDF: #{entry[:name]}"
            end
            unless data.end_with?("%%EOF\n")
              raise PreflightError, "Invalid PDF EOF marker: #{entry[:name]}"
            end
          end

          def utf8_source(entry)
            source = entry[:data].dup.force_encoding(Encoding::UTF_8)
            unless source.valid_encoding?
              raise PreflightError, "#{entry[:name]} is not valid UTF-8"
            end

            source
          end

          def resolve_version(entries, version)
            resolved = version.nil? ? extract_version(entries) : version.to_s.strip
            if resolved.empty? || resolved.include?('..') ||
               !resolved.match?(VERSION_PATTERN)
              raise PreflightError, "Invalid release version: #{resolved.inspect}"
            end

            resolved
          end

          def extract_version(entries)
            root_entry = entries.find { |entry| entry[:name] == ROOT_FILE }
            source = utf8_source(root_entry)
            match = source.match(/\.version\s*=\s*['"]([^'"]+)['"]/)
            raise PreflightError, "Unable to read extension version from #{ROOT_FILE}" if match.nil?

            match[1].strip
          end

          def validate_entry_name!(name)
            if name.empty? || name.include?("\0") || name.include?('\\') ||
               name.start_with?('/') || name.include?(':')
              raise VerificationError, "Unsafe ZIP entry path: #{name.inspect}"
            end

            segments = name.split('/', -1)
            if segments.any? { |segment| segment.empty? || segment == '.' || segment == '..' }
              raise VerificationError, "Unsafe ZIP entry path: #{name.inspect}"
            end

            return if name == ROOT_FILE || name.start_with?("#{SUPPORT_DIR}/")

            raise VerificationError, "Unexpected entry outside #{SUPPORT_DIR}/: #{name}"
          end

          def raw_deflate(payload)
            deflater = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
            begin
              deflater.deflate(payload, Zlib::FINISH)
            ensure
              deflater.close unless deflater.closed?
            end
          end

          def pack_local_header(crc, compressed_size, uncompressed_size, name_len)
            [
              LOCAL_FILE_HEADER_SIG, ZIP_VERSION, UTF8_FLAG, DEFLATE_METHOD,
              DOS_TIME, DOS_DATE, crc, compressed_size, uncompressed_size,
              name_len, 0
            ].pack('VvvvvvVVVvv')
          end

          def pack_central_header(crc, compressed_size, uncompressed_size, name_len, offset)
            [
              CENTRAL_DIR_HEADER_SIG, ZIP_VERSION, ZIP_VERSION, UTF8_FLAG,
              DEFLATE_METHOD, DOS_TIME, DOS_DATE, crc, compressed_size,
              uncompressed_size, name_len, 0, 0, 0, 0, 0, offset
            ].pack('VvvvvvvVVVvvvvvVV')
          end

          def pack_eocd(entry_count, cd_size, cd_offset)
            [
              END_OF_CENTRAL_DIR_SIG, 0, 0, entry_count, entry_count,
              cd_size, cd_offset, 0
            ].pack('VvvvvVVv')
          end

          def write_atomic(path, bytes)
            dir = File.dirname(path)
            FileUtils.mkdir_p(dir)
            temp_path = allocate_temp_path(dir, File.basename(path))
            File.binwrite(temp_path, bytes)
            yield temp_path if block_given?
            replace_file(temp_path, path)
            path
          rescue StandardError
            File.delete(temp_path) if temp_path && File.exist?(temp_path)
            raise
          end

          def allocate_temp_path(dir, basename)
            loop do
              candidate = File.join(
                dir, ".#{basename}.tmp-#{Process.pid}-#{rand(1_000_000_000)}"
              )
              return candidate unless File.exist?(candidate)
            end
          end

          def replace_file(temp_path, path)
            File.rename(temp_path, path)
          rescue SystemCallError
            raise unless File.exist?(path)

            File.delete(path)
            File.rename(temp_path, path)
          end

          def find_eocd_offset(bytes)
            min_offset = [bytes.bytesize - EOCD_MIN_SIZE - MAX_COMMENT_SIZE, 0].max
            max_offset = bytes.bytesize - EOCD_MIN_SIZE
            signature = [END_OF_CENTRAL_DIR_SIG].pack('V')
            position = max_offset
            while position >= min_offset
              return position if bytes.byteslice(position, 4) == signature

              position -= 1
            end
            nil
          end

          def parse_eocd(bytes, offset)
            raw = bytes.byteslice(offset, EOCD_MIN_SIZE)
            if raw.nil? || raw.bytesize != EOCD_MIN_SIZE
              raise VerificationError, 'Truncated EOCD record'
            end

            fields = raw.unpack('VvvvvVVv')
            sig, disk_no, cd_disk, entries_disk, entry_count, cd_size, cd_offset, comment_len = fields
            raise VerificationError, 'Invalid EOCD signature' unless sig == END_OF_CENTRAL_DIR_SIG
            unless disk_no.zero? && cd_disk.zero?
              raise VerificationError, 'Multi-disk ZIP archives are not supported'
            end
            unless entries_disk == entry_count
              raise VerificationError, 'Inconsistent EOCD entry counts'
            end
            if offset + EOCD_MIN_SIZE + comment_len != bytes.bytesize
              raise VerificationError, 'EOCD comment length does not match archive size'
            end

            { entry_count: entry_count, cd_offset: cd_offset, cd_size: cd_size }
          end

          def parse_central_header(bytes, position, cd_end)
            if position.negative? || position + CENTRAL_HEADER_SIZE > cd_end
              raise VerificationError, 'Central Directory header out of bounds'
            end

            fields = bytes.byteslice(position, CENTRAL_HEADER_SIZE)
                           .unpack('VvvvvvvVVVvvvvvVV')
            sig = fields[0]
            raise VerificationError, 'Invalid Central Directory signature' unless sig == CENTRAL_DIR_HEADER_SIG

            name_len = fields[10]
            extra_len = fields[11]
            comment_len = fields[12]
            name_start = position + CENTRAL_HEADER_SIZE
            if name_start + name_len > cd_end
              raise VerificationError, 'Central Directory filename out of bounds'
            end

            name_bytes = bytes.byteslice(name_start, name_len)
            {
              flags: fields[3],
              method: fields[4],
              crc: fields[7],
              compressed_size: fields[8],
              uncompressed_size: fields[9],
              name_len: name_len,
              extra_len: extra_len,
              comment_len: comment_len,
              local_offset: fields[16],
              name_bytes: name_bytes
            }
          end

          def decode_entry_name(name_bytes)
            name = name_bytes.dup.force_encoding(Encoding::UTF_8)
            raise VerificationError, 'ZIP entry name is not valid UTF-8' unless name.valid_encoding?

            name
          end

          def parse_local_entry(bytes, central, name, cd_offset)
            offset = central[:local_offset]
            if offset.negative? || offset + LOCAL_HEADER_SIZE > cd_offset
              raise VerificationError, "Local header out of bounds for #{name}"
            end

            raw = bytes.byteslice(offset, LOCAL_HEADER_SIZE)
            fields = raw.unpack('VvvvvvVVVvv')
            sig = fields[0]
            raise VerificationError, "Invalid Local File Header signature for #{name}" unless sig == LOCAL_FILE_HEADER_SIG

            local_name_len = fields[9]
            local_extra_len = fields[10]
            if local_name_len != central[:name_len]
              raise VerificationError, "Local filename length mismatch for #{name}"
            end

            local_name_bytes = bytes.byteslice(offset + LOCAL_HEADER_SIZE, local_name_len)
            if local_name_bytes != central[:name_bytes]
              raise VerificationError, "Local filename mismatch for #{name}"
            end
            if fields[2] != central[:flags] || fields[3] != central[:method]
              raise VerificationError, "Local header flags/method mismatch for #{name}"
            end
            unless fields[6] == central[:crc] &&
                   fields[7] == central[:compressed_size] &&
                   fields[8] == central[:uncompressed_size]
              raise VerificationError, "Local header CRC/size mismatch for #{name}"
            end
            raise VerificationError, "Unsupported compression method for #{name}" unless central[:method] == DEFLATE_METHOD

            payload_start = offset + LOCAL_HEADER_SIZE + local_name_len + local_extra_len
            payload_end = payload_start + central[:compressed_size]
            if payload_end > cd_offset
              raise VerificationError, "Compressed payload out of bounds for #{name}"
            end

            {
              local_offset: offset,
              payload_start: payload_start,
              payload_end: payload_end
            }
          end

          def decompress_entry(central, local, bytes, name)
            compressed = bytes.byteslice(
              local[:payload_start], central[:compressed_size]
            )
            inflater = Zlib::Inflate.new(-Zlib::MAX_WBITS)
            begin
              data = inflater.inflate(compressed)
              data << inflater.finish
              unless inflater.finished? && inflater.total_in == compressed.bytesize
                raise VerificationError, "Incomplete compressed stream for #{name}"
              end
            rescue Zlib::Error => e
              raise VerificationError, "Failed to decompress #{name}: #{e.message}"
            ensure
              inflater.close unless inflater.closed?
            end
            data
          end

          def verify_entry_data!(central, data, name)
            if data.bytesize != central[:uncompressed_size]
              raise VerificationError, "Uncompressed size mismatch for #{name}"
            end

            actual_crc = Zlib.crc32(data)
            unless actual_crc == central[:crc]
              raise VerificationError, "CRC32 mismatch for #{name}"
            end
          end

          def ranges_overlap?(first, second)
            first[0] < second[1] && second[0] < first[1]
          end
        end
      end
    end
  end
end

if File.expand_path(__FILE__.dup.force_encoding('UTF-8')) == File.expand_path($PROGRAM_NAME)
  project_root = File.expand_path('..', __dir__.dup.force_encoding('UTF-8'))
  packager = DevName::ProfileAssembly::Release::RbzPackager
  archive_path = packager.build(
    src_dir: File.join(project_root, 'src'),
    output_dir: File.join(project_root, 'dist')
  )
  archive_entries = packager.verify_rbz(archive_path)
  $stdout.write("Built #{archive_path} (#{archive_entries.size} entries, #{File.size(archive_path)} bytes)\n")
end
