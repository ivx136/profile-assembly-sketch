# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'time'
require 'tmpdir'

module DevName
  module ProfileAssembly
    module Core
      module Library
        Sketchup.require 'dev_profile_assembly/core/schema/profile_spec' unless defined?(Schema::ProfileSpec)
        Sketchup.require 'dev_profile_assembly/core/schema/assembly_spec' unless defined?(Schema::AssemblySpec)

        # Raised for invalid operations or corrupt preset library data.
        class LibraryError < StandardError; end

        # Cross-platform local preset store for single profiles and assemblies.
        # Records are validated through ProfileSpec/AssemblySpec and written
        # atomically inside per-kind directories under base_dir.
        class PresetStore
          LibraryError = Library::LibraryError

          LIBRARY_VERSION = '1.0'
          VALID_KINDS = %w[profile assembly].freeze
          CONFLICT_MODES = %w[skip overwrite rename].freeze
          MAX_IMPORT_BYTES = 1_048_576

          MAX_NAME_LENGTH = 120
          MAX_ID_LENGTH = 80
          ID_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/.freeze
          RESERVED_WINDOWS_NAMES = /\A(?:con|prn|aux|nul|com[1-9]|lpt[1-9])\z/i.freeze
          SPEC_CLASSES = {
            'profile' => Schema::ProfileSpec,
            'assembly' => Schema::AssemblySpec
          }.freeze

          attr_reader :base_dir

          class << self
            def default_base_dir
              if windows_platform?
                appdata = ENV['APPDATA']
                if appdata && !appdata.strip.empty?
                  return File.join(appdata, 'DevName', 'ProfileAssembly', 'presets')
                end
              elsif mac_platform?
                home = ENV['HOME']
                home = Dir.home if home.nil? || home.strip.empty?
                if home && !home.strip.empty?
                  return File.join(
                    home, 'Library', 'Application Support',
                    'DevName', 'ProfileAssembly', 'presets'
                  )
                end
              else
                home = ENV['HOME']
                home = Dir.home if home.nil? || home.strip.empty?
                if home && !home.strip.empty?
                  return File.join(home, '.local', 'share', 'DevName', 'ProfileAssembly', 'presets')
                end
              end

              Dir.tmpdir
            rescue StandardError
              Dir.tmpdir
            end

            private

            def windows_platform?
              File::ALT_SEPARATOR == '\\' || RUBY_PLATFORM.match?(/mswin|mingw|cygwin/i)
            end

            def mac_platform?
              RUBY_PLATFORM.match?(/darwin/i)
            end
          end

          def initialize(base_dir: nil)
            raw_path = base_dir.nil? ? self.class.default_base_dir : base_dir
            path = raw_path.respond_to?(:to_path) ? raw_path.to_path : raw_path
            unless path.is_a?(String) && !path.strip.empty?
              raise LibraryError, 'base_dir must be a non-empty path String.'
            end
            raise LibraryError, 'base_dir must not contain null bytes.' if path.include?("\0")

            @base_dir = File.expand_path(path)
          rescue ArgumentError, TypeError => e
            raise LibraryError, "Invalid base_dir: #{e.message}"
          end

          def list(kind)
            kind = normalize_kind(kind)
            sorted_records(kind).map do |record|
              {
                id: record[:id],
                name: record[:name],
                kind: record[:kind],
                updated_at: record[:updated_at]
              }
            end
          end

          def get(kind, name_or_id)
            kind = normalize_kind(kind)
            candidate = identifier_string(name_or_id)
            return nil if candidate.nil?

            if safe_id?(candidate)
              path = entry_path(kind, candidate)
              return public_record(parse_record_file(kind, candidate, path)) if File.file?(path)
            end

            record = load_valid_records(kind).find { |item| item[:name] == candidate }
            record ? public_record(record) : nil
          end

          def save(kind, name, spec_or_hash)
            kind = normalize_kind(kind)
            normalized_name = normalize_name(name)
            spec = coerce_spec(kind, spec_or_hash)

            existing = find_valid_record_by_name(kind, normalized_name)
            id = existing ? existing[:id] : allocate_id(kind, normalized_name)
            updated_at = Time.now.utc.iso8601
            payload = {
              'id' => id,
              'name' => normalized_name,
              'kind' => kind,
              'spec' => spec.to_h,
              'updated_at' => updated_at
            }

            atomic_write(entry_path(kind, id), "#{JSON.generate(payload)}\n")
            public_record(
              id: id,
              name: normalized_name,
              kind: kind,
              spec: spec,
              updated_at: updated_at
            )
          end

          def delete(kind, name_or_id)
            kind = normalize_kind(kind)
            candidate = identifier_string(name_or_id)
            return false if candidate.nil?

            if safe_id?(candidate)
              path = entry_path(kind, candidate)
              if File.file?(path)
                File.delete(path)
                return true
              end
            end

            record = load_valid_records(kind).find { |item| item[:name] == candidate }
            return false unless record

            path = entry_path(kind, record[:id])
            return false unless File.file?(path)

            File.delete(path)
            true
          rescue Errno::ENOENT
            false
          end

          def export_bundle(path, kinds: VALID_KINDS)
            export_path = normalize_output_path(path)
            selected = normalize_kinds(kinds)
            bundle = {
              'library_version' => LIBRARY_VERSION,
              'exported_at' => Time.now.utc.iso8601,
              'profiles' => selected.include?('profile') ? export_entries('profile') : [],
              'assemblies' => selected.include?('assembly') ? export_entries('assembly') : []
            }

            atomic_write(export_path, "#{JSON.generate(bundle)}\n")
            bundle
          end

          def import_bundle(path, on_conflict: 'skip')
            mode = normalize_conflict_mode(on_conflict)
            input_path = normalize_input_path(path)
            raise LibraryError, "Bundle file not found: #{input_path}" unless File.file?(input_path)
            raise LibraryError, 'Bundle file exceeds maximum import size.' if File.size(input_path) > MAX_IMPORT_BYTES

            content = read_utf8_file(input_path)
            raise LibraryError, 'Bundle file exceeds maximum import size.' if content.bytesize > MAX_IMPORT_BYTES

            parsed = JSON.parse(content)
            raise LibraryError, 'Bundle JSON must be an object.' unless parsed.is_a?(Hash)

            version = parsed['library_version']
            unless version == LIBRARY_VERSION
              raise LibraryError, "Unsupported library_version: #{version.inspect}"
            end

            profiles = extract_bundle_collection(parsed, 'profiles')
            assemblies = extract_bundle_collection(parsed, 'assemblies')
            summary = { imported: 0, skipped: 0, overwritten: 0, renamed: 0, errors: [] }
            import_entries('profile', profiles, 'profiles', mode, summary)
            import_entries('assembly', assemblies, 'assemblies', mode, summary)
            summary
          rescue JSON::ParserError, EncodingError => e
            raise LibraryError, "Invalid bundle JSON: #{e.message}"
          end

          private

          def normalize_kind(kind)
            value = kind.is_a?(Symbol) ? kind.to_s : kind
            unless value.is_a?(String) && VALID_KINDS.include?(value)
              raise LibraryError, "Unsupported preset kind: #{kind.inspect}"
            end

            value
          end

          def normalize_name(raw_name)
            unless raw_name.is_a?(String)
              raise LibraryError, 'Preset name must be a String.'
            end

            candidate = raw_name.dup
            if candidate.encoding == Encoding::BINARY
              candidate = candidate.force_encoding(Encoding::UTF_8)
            end
            raise LibraryError, 'Preset name must be valid UTF-8.' unless candidate.valid_encoding?

            candidate = candidate.encode(Encoding::UTF_8) unless candidate.encoding == Encoding::UTF_8
            trimmed = candidate.strip
            raise LibraryError, 'Preset name must not be empty.' if trimmed.empty?
            if trimmed.length > MAX_NAME_LENGTH
              raise LibraryError, "Preset name is too long (max #{MAX_NAME_LENGTH} characters)."
            end
            if trimmed.match?(/[\x00-\x1f\x7f]/)
              raise LibraryError, 'Preset name must not contain control characters.'
            end

            trimmed
          rescue EncodingError => e
            raise LibraryError, "Invalid preset name encoding: #{e.message}"
          end

          def identifier_string(raw)
            return nil unless raw.is_a?(String)

            candidate = raw
            if candidate.encoding == Encoding::BINARY
              candidate = candidate.dup.force_encoding(Encoding::UTF_8)
            end
            return nil unless candidate.valid_encoding?
            return nil if candidate.empty?

            candidate
          rescue EncodingError
            nil
          end

          def coerce_spec(kind, spec_or_hash)
            expected = SPEC_CLASSES.fetch(kind)
            spec = if spec_or_hash.is_a?(expected)
                     spec_or_hash
                   elsif spec_or_hash.is_a?(Hash)
                     expected.from_hash(spec_or_hash)
                   else
                     raise LibraryError, "Expected #{expected} or Hash for #{kind} preset."
                   end

            spec.validate!
            spec
          rescue Schema::ProfileSpec::ValidationError, Schema::AssemblySpec::ValidationError,
                 ArgumentError, TypeError, EncodingError => e
            raise LibraryError, "Invalid #{kind} spec: #{e.message}"
          end

          def normalize_conflict_mode(mode)
            value = mode.is_a?(Symbol) ? mode.to_s : mode
            unless value.is_a?(String) && CONFLICT_MODES.include?(value)
              raise LibraryError, "Unsupported conflict mode: #{mode.inspect}"
            end

            value
          end

          def normalize_kinds(kinds)
            values = kinds.is_a?(Array) ? kinds : [kinds]
            values.map { |kind| normalize_kind(kind) }.uniq
          end

          def normalize_output_path(path)
            normalize_path_argument(path, 'Output path')
          end

          def normalize_input_path(path)
            normalize_path_argument(path, 'Input path')
          end

          def normalize_path_argument(path, label)
            raw = path.respond_to?(:to_path) ? path.to_path : path
            unless raw.is_a?(String) && !raw.strip.empty?
              raise LibraryError, "#{label} must be a non-empty path String."
            end
            raise LibraryError, "#{label} must not contain null bytes." if raw.include?("\0")

            expanded = File.expand_path(raw)
            if label == 'Output path' && File.directory?(expanded)
              raise LibraryError, "#{label} points to a directory."
            end
            expanded
          rescue ArgumentError, TypeError => e
            raise LibraryError, "Invalid #{label}: #{e.message}"
          end

          def kind_dir(kind)
            File.join(@base_dir, "#{kind}s")
          end

          def entry_path(kind, id)
            expanded_dir = File.expand_path(kind_dir(kind))
            separator = expanded_dir.end_with?(File::SEPARATOR) ? '' : File::SEPARATOR
            path = File.expand_path(File.join(expanded_dir, "#{id}.json"))
            unless path.start_with?("#{expanded_dir}#{separator}")
              raise LibraryError, 'Resolved preset path escapes library directory.'
            end

            path
          end

          def safe_id?(candidate)
            return false unless candidate.is_a?(String)
            return false if candidate.length > MAX_ID_LENGTH
            return false unless ID_PATTERN.match?(candidate)

            !RESERVED_WINDOWS_NAMES.match?(candidate)
          end

          def base_id_for(name)
            slug = name.downcase.gsub(/[^a-z0-9_-]+/, '-')
            slug = slug.gsub(/-+/, '-').gsub(/\A[-_]+/, '').gsub(/[-_]+\z/, '')
            slug = slug[0, 56].to_s.sub(/[-_]+\z/, '')
            if slug.empty?
              slug = "preset-#{fingerprint(name)}"
            elsif RESERVED_WINDOWS_NAMES.match?(slug)
              slug = "preset-#{slug}"
            end
            slug
          end

          def allocate_id(kind, name)
            base = base_id_for(name)
            candidate = base
            return candidate unless File.exist?(entry_path(kind, candidate))

            token = fingerprint(name)
            candidate = "#{base}-#{token}"
            suffix = 2
            while File.exist?(entry_path(kind, candidate))
              candidate = "#{base}-#{token}-#{suffix}"
              suffix += 1
            end
            candidate
          end

          def fingerprint(text)
            hash = 2_166_136_261
            text.each_byte do |byte|
              hash ^= byte
              hash = (hash * 16_777_619) & 0xffff_ffff
            end
            format('%08x', hash)
          end

          def sorted_records(kind)
            load_valid_records(kind).sort_by do |record|
              [record[:name].downcase, record[:name], record[:id]]
            end
          end

          def find_valid_record_by_name(kind, name)
            load_valid_records(kind).find { |record| record[:name] == name }
          end

          def load_valid_records(kind)
            dir = kind_dir(kind)
            return [] unless Dir.exist?(dir)

            Dir.children(dir).sort.each_with_object([]) do |entry, records|
              next unless entry.end_with?('.json')

              id = entry.delete_suffix('.json')
              next unless safe_id?(id)

              path = File.join(dir, entry)
              next unless File.file?(path)

              begin
                records << parse_record_file(kind, id, path)
              rescue LibraryError, SystemCallError
                next
              end
            end
          rescue SystemCallError
            []
          end

          def parse_record_file(kind, expected_id, path)
            if File.size(path) > MAX_IMPORT_BYTES
              raise LibraryError, "Preset file '#{expected_id}' exceeds maximum size."
            end

            parsed = JSON.parse(read_utf8_file(path))
            validate_record_payload!(kind, expected_id, parsed)
          rescue LibraryError
            raise
          rescue JSON::ParserError, EncodingError, SystemCallError => e
            raise LibraryError, "Corrupt preset file '#{expected_id}': #{e.message}"
          end

          def validate_record_payload!(kind, expected_id, payload)
            raise LibraryError, 'Preset record must be a JSON object.' unless payload.is_a?(Hash)

            id = payload['id']
            name = payload['name']
            record_kind = payload['kind']
            updated_at = payload['updated_at']
            unless id.is_a?(String) && id == expected_id && safe_id?(id)
              raise LibraryError, 'Preset record id does not match filename.'
            end
            raise LibraryError, 'Preset record kind does not match.' unless record_kind == kind

            normalized_name = normalize_name(name)
            raise LibraryError, 'Preset record name is not normalized.' unless normalized_name == name
            unless updated_at.is_a?(String) && !updated_at.strip.empty?
              raise LibraryError, 'Preset record updated_at is invalid.'
            end

            spec = coerce_spec(kind, payload['spec'])
            { id: id, name: name, kind: kind, spec: spec, updated_at: updated_at }
          end

          def public_record(record)
            {
              id: record[:id],
              name: record[:name],
              kind: record[:kind],
              spec: record[:spec],
              spec_hash: record[:spec].to_h,
              updated_at: record[:updated_at]
            }
          end

          def export_entries(kind)
            sorted_records(kind).map do |record|
              {
                'id' => record[:id],
                'name' => record[:name],
                'spec' => record[:spec].to_h,
                'updated_at' => record[:updated_at]
              }
            end
          end

          def extract_bundle_collection(parsed, key)
            return [] unless parsed.key?(key)

            collection = parsed[key]
            raise LibraryError, "Bundle #{key} must be an Array." unless collection.is_a?(Array)

            collection
          end

          def import_entries(kind, entries, label, mode, summary)
            entries.each_with_index do |entry, index|
              begin
                name, spec = parse_bundle_entry(kind, entry)
                existing = find_valid_record_by_name(kind, name)
                if existing
                  handle_conflict(kind, name, spec, mode, summary)
                else
                  save(kind, name, spec)
                  summary[:imported] += 1
                end
              rescue LibraryError => e
                summary[:errors] << "#{label}[#{index}]: #{e.message}"
              end
            end
          end

          def handle_conflict(kind, name, spec, mode, summary)
            case mode
            when 'skip'
              summary[:skipped] += 1
            when 'overwrite'
              save(kind, name, spec)
              summary[:overwritten] += 1
            when 'rename'
              renamed = next_available_name(kind, name)
              save(kind, renamed, spec)
              summary[:renamed] += 1
            end
          end

          def next_available_name(kind, original)
            existing_names = load_valid_records(kind).each_with_object({}) do |record, index|
              index[record[:name]] = true
            end
            number = 2
            loop do
              suffix = " (#{number})"
              base = original
              if base.length + suffix.length > MAX_NAME_LENGTH
                base = base[0, MAX_NAME_LENGTH - suffix.length].to_s.rstrip
              end
              candidate = "#{base}#{suffix}"
              return candidate unless existing_names.key?(candidate)

              number += 1
            end
          end

          def parse_bundle_entry(kind, entry)
            raise LibraryError, 'Bundle entry must be an object.' unless entry.is_a?(Hash)

            has_spec = entry.key?('spec') || entry.key?(:spec)
            raw_spec = if has_spec
                         entry.key?('spec') ? entry['spec'] : entry[:spec]
                       else
                         entry
                       end
            explicit_name = entry.key?('name') ? entry['name'] : entry[:name]
            raise LibraryError, 'Preset spec must be an object.' unless raw_spec.is_a?(Hash)

            spec = coerce_spec(kind, raw_spec)
            name = if explicit_name.nil?
                     derive_name(kind, spec)
                   else
                     normalize_name(explicit_name)
                   end
            [name, spec]
          end

          def derive_name(kind, spec)
            raw = kind == 'profile' ? spec.profile_name : spec.assembly_name
            candidate = raw.to_s.strip
            if candidate.empty?
              candidate = kind == 'profile' ? 'Imported Profile' : 'Imported Assembly'
            end
            normalize_name(candidate)
          end

          def read_utf8_file(path)
            content = File.binread(path).force_encoding(Encoding::UTF_8)
            raise LibraryError, 'File is not valid UTF-8.' unless content.valid_encoding?

            content
          rescue SystemCallError => e
            raise LibraryError, "Unable to read file: #{e.message}"
          end

          def atomic_write(path, content)
            dir = File.dirname(path)
            FileUtils.mkdir_p(dir)
            tmp_path = nil
            file = nil
            begin
              tmp_path, file = create_temp_file(dir, File.basename(path))
              file.write(content)
              file.flush
              file.fsync
            ensure
              file.close unless file.nil? || file.closed?
            end
            replace_file(tmp_path, path)
            tmp_path = nil
          ensure
            File.delete(tmp_path) if tmp_path && File.exist?(tmp_path)
          end

          def create_temp_file(dir, base_name)
            attempt = 0
            loop do
              name = ".#{base_name}.#{Process.pid}.#{Thread.current.object_id}.#{attempt}.tmp"
              path = File.join(dir, name)
              begin
                file = File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::BINARY)
                return [path, file]
              rescue Errno::EEXIST
                attempt += 1
              end
            end
          end

          def replace_file(tmp_path, path)
            File.rename(tmp_path, path)
          rescue Errno::EEXIST, Errno::EACCES, Errno::EPERM
            windows = File::ALT_SEPARATOR == '\\' || RUBY_PLATFORM.match?(/mswin|mingw|cygwin/i)
            raise unless windows && File.exist?(path)

            File.delete(path)
            File.rename(tmp_path, path)
          end
        end
      end
    end
  end
end
