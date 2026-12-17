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

        # Internal marker for scanner-skippable corrupt/symlink preset records.
        class CorruptPresetError < LibraryError; end

        # Cross-platform local preset store for single profiles and assemblies.
        # Records are validated through ProfileSpec/AssemblySpec and written
        # atomically inside per-kind directories under base_dir.
        class PresetStore
          LibraryError = Library::LibraryError
          CorruptPresetError = Library::CorruptPresetError

          LIBRARY_VERSION = '1.0'
          VALID_KINDS = %w[profile assembly].freeze
          CONFLICT_MODES = %w[skip overwrite rename].freeze
          MAX_IMPORT_BYTES = 1_048_576
          MAX_RECORD_BYTES = MAX_IMPORT_BYTES

          MAX_NAME_LENGTH = 120
          MAX_ID_LENGTH = 80
          ID_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/.freeze
          RESERVED_WINDOWS_NAMES = /\A(?:con|prn|aux|nul|com[1-9]|lpt[1-9])\z/i.freeze
          KIND_DIRECTORIES = {
            'profile' => 'profiles',
            'assembly' => 'assemblies'
          }.freeze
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
            validate_directory_chain!(@base_dir)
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

            dir = safe_kind_dir_for_read(kind)
            return nil if dir.nil?

            resolved = resolve_identifier(kind, candidate, dir: dir)
            return public_record(resolved[:record]) if resolved[:record]
            return nil unless resolved[:exact_path]

            public_record(parse_record_file(kind, candidate, resolved[:exact_path], dir))
          end

          def save(kind, name, spec_or_hash)
            kind = normalize_kind(kind)
            normalized_name = normalize_name(name)
            spec = coerce_spec(kind, spec_or_hash)
            dir = ensure_kind_dir!(kind)
            records = load_valid_records(kind, dir: dir)
            index = build_index_from_records(records)
            existing = records.find { |record| record[:name] == normalized_name }
            id = existing ? existing[:id] : allocate_id(kind, normalized_name, dir: dir, index: index)
            record = write_record(kind, normalized_name, spec, id, dir: dir)
            public_record(record)
          end

          def delete(kind, name_or_id)
            kind = normalize_kind(kind)
            candidate = identifier_string(name_or_id)
            return false if candidate.nil?

            dir = safe_kind_dir_for_read(kind)
            return false if dir.nil?

            resolved = resolve_identifier(kind, candidate, dir: dir)
            path = if resolved[:record]
                     build_entry_path(resolved[:record][:id], dir)
                   else
                     resolved[:exact_path]
                   end
            return false unless path

            validate_existing_preset_file!(path, dir, allow_missing: false)
            delete_file!(path)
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

            atomic_write(export_path, "#{JSON.generate(bundle)}\n", label: 'bundle export')
            bundle
          end

          def import_bundle(path, on_conflict: 'skip')
            mode = normalize_conflict_mode(on_conflict)
            input_path = normalize_input_path(path)
            content = read_limited_file(input_path, MAX_IMPORT_BYTES, label: 'Bundle file')
            parsed = JSON.parse(content)
            raise LibraryError, 'Bundle JSON must be an object.' unless parsed.is_a?(Hash)

            version = parsed['library_version']
            unless version == LIBRARY_VERSION
              raise LibraryError, "Unsupported library_version: #{version.inspect}"
            end

            profiles = extract_bundle_collection(parsed, 'profiles')
            assemblies = extract_bundle_collection(parsed, 'assemblies')
            summary = { imported: 0, skipped: 0, overwritten: 0, renamed: 0, errors: [] }
            indices = {
              'profile' => build_import_index('profile'),
              'assembly' => build_import_index('assembly')
            }
            import_entries('profile', profiles, 'profiles', mode, summary, indices['profile'])
            import_entries('assembly', assemblies, 'assemblies', mode, summary, indices['assembly'])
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
            if candidate.match?(/[\x00-\x1f\x7f]/)
              raise LibraryError, 'Preset name must not contain control characters.'
            end

            trimmed = candidate.strip
            raise LibraryError, 'Preset name must not be empty.' if trimmed.empty?
            if trimmed.length > MAX_NAME_LENGTH
              raise LibraryError, "Preset name is too long (max #{MAX_NAME_LENGTH} characters)."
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
            expanded = normalize_path_argument(path, 'Output path')
            validate_directory_chain!(File.dirname(expanded))
            begin
              stat = File.lstat(expanded)
            rescue Errno::ENOENT
              return expanded
            rescue SystemCallError, IOError => e
              raise LibraryError, "Invalid Output path: #{e.message}"
            end
            raise LibraryError, 'Output path must not be a symlink.' if stat.symlink?
            raise LibraryError, 'Output path points to a directory.' if stat.directory?
            unless stat.file?
              raise LibraryError, 'Output path must point to a regular file.'
            end

            expanded
          end

          def normalize_input_path(path)
            expanded = normalize_path_argument(path, 'Input path')
            validate_directory_chain!(File.dirname(expanded))
            expanded
          end

          def normalize_path_argument(path, label)
            raw = path.respond_to?(:to_path) ? path.to_path : path
            unless raw.is_a?(String) && !raw.strip.empty?
              raise LibraryError, "#{label} must be a non-empty path String."
            end
            raise LibraryError, "#{label} must not contain null bytes." if raw.include?("\0")

            File.expand_path(raw)
          rescue ArgumentError, TypeError => e
            raise LibraryError, "Invalid #{label}: #{e.message}"
          end

          def kind_dir_name(kind)
            KIND_DIRECTORIES.fetch(kind)
          end

          def kind_dir(kind)
            File.join(@base_dir, kind_dir_name(kind))
          end

          def canonical_base_dir!(create: false)
            validate_directory_chain!(@base_dir)
            if create && !Dir.exist?(@base_dir)
              begin
                FileUtils.mkdir_p(@base_dir)
              rescue SystemCallError, IOError => e
                raise LibraryError, "Unable to create preset base directory: #{e.message}"
              end
            end
            validate_directory_chain!(@base_dir)
            return nil unless Dir.exist?(@base_dir)

            begin
              File.realpath(@base_dir)
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to resolve preset base directory: #{e.message}"
            end
          end

          def safe_kind_dir_for_read(kind)
            base_real = canonical_base_dir!(create: false)
            return nil if base_real.nil?

            expected = kind_dir(kind)
            validate_directory_chain!(expected)
            return nil unless Dir.exist?(expected)

            dir_real = begin
              File.realpath(expected)
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to resolve preset directory: #{e.message}"
            end
            unless contained_path?(dir_real, base_real)
              raise LibraryError, 'Preset directory escapes library base directory.'
            end

            dir_real
          end

          def ensure_kind_dir!(kind)
            base_real = canonical_base_dir!(create: true)
            expected = kind_dir(kind)
            validate_directory_chain!(expected)
            if !Dir.exist?(expected)
              begin
                FileUtils.mkdir_p(expected)
              rescue SystemCallError, IOError => e
                raise LibraryError, "Unable to create preset directory: #{e.message}"
              end
            end
            validate_directory_chain!(expected)
            dir_real = begin
              File.realpath(expected)
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to resolve preset directory: #{e.message}"
            end
            unless contained_path?(dir_real, base_real)
              raise LibraryError, 'Preset directory escapes library base directory.'
            end

            dir_real
          end

          def validate_directory_chain!(path)
            expanded = File.expand_path(path)
            each_path_prefix(expanded).each do |prefix|
              stat = begin
                File.lstat(prefix)
              rescue Errno::ENOENT, Errno::ENOTDIR
                break
              end
              if stat.symlink?
                raise LibraryError, "Library path must not contain symlinks: #{prefix}"
              end
              unless stat.directory?
                raise LibraryError, "Library path component is not a directory: #{prefix}"
              end
              next unless windows_platform?

              real = begin
                File.realpath(prefix)
              rescue SystemCallError, IOError => e
                raise LibraryError, "Unable to resolve library path component: #{e.message}"
              end
              unless same_path?(real, prefix)
                raise LibraryError, "Library path must not contain junctions: #{prefix}"
              end
            end
          rescue LibraryError
            raise
          rescue SystemCallError, IOError => e
            raise LibraryError, "Unable to validate library path: #{e.message}"
          end

          def each_path_prefix(expanded)
            windows = windows_platform?
            normalized = windows ? expanded.tr('\\', '/') : expanded
            prefixes = []
            if windows && normalized.start_with?('//')
              parts = normalized.sub(%r{\A//}, '').split('/')
              return [expanded] if parts.size < 2

              current = "//#{parts[0]}/#{parts[1]}"
              prefixes << current
              parts[2..].to_a.each do |part|
                next if part.empty?

                current = "#{current}/#{part}"
                prefixes << current
              end
              return prefixes
            end

            if windows && normalized.match?(/\A[A-Za-z]:/)
              current = "#{normalized[0, 2]}/"
              prefixes << current
              normalized[3..].to_s.split('/').each do |part|
                next if part.empty?

                current = current.end_with?('/') ? "#{current}#{part}" : "#{current}/#{part}"
                prefixes << current
              end
              return prefixes
            end

            prefixes << '/'
            current = ''
            normalized.sub(%r{\A/+}, '').split('/').each do |part|
              next if part.empty?

              current = "#{current}/#{part}"
              prefixes << current
            end
            prefixes
          end

          def comparable_path(path)
            windows_platform? ? path.to_s.tr('\\', '/').downcase : path.to_s
          end

          def same_path?(left, right)
            comparable_path(left) == comparable_path(right)
          end

          def contained_path?(child, parent)
            child_norm = comparable_path(child)
            parent_norm = comparable_path(parent)
            child_norm = child_norm.sub(%r{/+\z}, '') unless child_norm == '/'
            parent_norm = parent_norm.sub(%r{/+\z}, '') unless parent_norm == '/'
            prefix = parent_norm.end_with?('/') ? parent_norm : "#{parent_norm}/"
            child_norm.start_with?(prefix)
          end

          def windows_platform?
            File::ALT_SEPARATOR == '\\' || RUBY_PLATFORM.match?(/mswin|mingw|cygwin/i)
          end

          def build_entry_path(id, dir)
            raise LibraryError, 'Invalid preset id.' unless safe_id?(id)

            expanded_dir = File.expand_path(dir)
            path = File.expand_path(File.join(expanded_dir, "#{id}.json"))
            unless contained_path?(path, expanded_dir)
              raise LibraryError, 'Resolved preset path escapes library directory.'
            end

            path
          end

          def validate_existing_preset_file!(path, dir, allow_missing:)
            expanded_dir = File.expand_path(dir)
            unless contained_path?(path, expanded_dir)
              raise LibraryError, 'Resolved preset path escapes library directory.'
            end

            stat = begin
              File.lstat(path)
            rescue Errno::ENOENT
              return nil if allow_missing
              raise CorruptPresetError, "Preset file not found: #{path}"
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to inspect preset file: #{e.message}"
            end
            raise CorruptPresetError, 'Preset file must not be a symlink.' if stat.symlink?
            raise CorruptPresetError, 'Preset path must be a regular file.' unless stat.file?

            real = begin
              File.realpath(path)
            rescue Errno::ENOENT
              raise CorruptPresetError, "Preset file not found: #{path}"
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to resolve preset file: #{e.message}"
            end
            unless contained_path?(real, expanded_dir)
              raise LibraryError, 'Preset file escapes library directory.'
            end

            stat
          end

          def exact_entry_path(dir, candidate)
            return nil unless safe_id?(candidate)

            file_name = "#{candidate}.json"
            return nil unless list_directory_children(dir).include?(file_name)

            File.join(dir, file_name)
          end

          def list_directory_children(dir)
            Dir.children(dir)
          rescue SystemCallError, IOError => e
            raise LibraryError, "Unable to list preset directory: #{e.message}"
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

          def fingerprint(text)
            hash = 2_166_136_261
            text.each_byte do |byte|
              hash ^= byte
              hash = (hash * 16_777_619) & 0xffff_ffff
            end
            format('%08x', hash)
          end

          def allocate_id(kind, name, dir:, index: nil)
            base = base_id_for(name)
            candidate = base
            return candidate unless id_taken_or_symlink?(dir, candidate, index)

            token = fingerprint(name)
            candidate = "#{base}-#{token}"
            suffix = 2
            while id_taken_or_symlink?(dir, candidate, index)
              candidate = "#{base}-#{token}-#{suffix}"
              suffix += 1
            end
            candidate
          end

          def id_taken_or_symlink?(dir, candidate, index)
            path = File.join(dir, "#{candidate}.json")
            stat = begin
              File.lstat(path)
            rescue Errno::ENOENT
              nil
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to inspect preset path: #{e.message}"
            end
            raise LibraryError, 'Preset file must not be a symlink.' if stat && stat.symlink?
            return true if stat
            return true if index && index[:ids_lower].key?(candidate.downcase)

            false
          end

          def empty_index
            { names: {}, ids: {}, ids_lower: {}, next_suffix_by_base: {} }
          end

          def build_index_from_records(records)
            index = empty_index
            records.each { |record| index_record!(index, record[:id], record[:name]) }
            index
          end

          def build_import_index(kind)
            dir = safe_kind_dir_for_read(kind)
            return empty_index if dir.nil?

            build_index_from_records(load_valid_records(kind, dir: dir))
          end

          def index_record!(index, id, name)
            index[:names][name] = id
            index[:ids][id] = name
            index[:ids_lower][id.downcase] = id
            index
          end

          def resolve_identifier(kind, candidate, dir:)
            records = load_valid_records(kind, dir: dir)
            matches = records.select do |record|
              record[:id] == candidate || record[:name] == candidate
            end.uniq { |record| [record[:id], record[:name]] }
            raise LibraryError, "Ambiguous preset identifier: #{candidate}" if matches.size > 1

            if matches.size == 1
              { record: matches.first, exact_path: nil }
            else
              { record: nil, exact_path: exact_entry_path(dir, candidate) }
            end
          end

          def sorted_records(kind)
            load_valid_records(kind).sort_by do |record|
              [record[:name].downcase, record[:name], record[:id]]
            end
          end

          def load_valid_records(kind, dir: nil)
            dir ||= safe_kind_dir_for_read(kind)
            return [] if dir.nil?

            list_directory_children(dir).sort.each_with_object([]) do |entry, records|
              next unless entry.end_with?('.json')

              id = entry.delete_suffix('.json')
              next unless safe_id?(id)

              path = File.join(dir, entry)
              begin
                records << parse_record_file(kind, id, path, dir)
              rescue CorruptPresetError
                next
              end
            end
          end

          def parse_record_file(kind, expected_id, path, dir)
            validate_existing_preset_file!(path, dir, allow_missing: false)
            content = read_limited_file(path, MAX_RECORD_BYTES, label: "Preset file '#{expected_id}'")
            parsed = begin
              JSON.parse(content)
            rescue JSON::ParserError, EncodingError => e
              raise CorruptPresetError, "Corrupt preset file '#{expected_id}': #{e.message}"
            end
            validate_record_payload_as_corrupt!(kind, expected_id, parsed)
          end

          def validate_record_payload_as_corrupt!(kind, expected_id, payload)
            validate_record_payload!(kind, expected_id, payload)
          rescue CorruptPresetError
            raise
          rescue LibraryError => e
            raise CorruptPresetError, "Corrupt preset file '#{expected_id}': #{e.message}"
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

          def write_record(kind, name, spec, id, dir:)
            path = build_entry_path(id, dir)
            validate_existing_preset_file!(path, dir, allow_missing: true)
            updated_at = Time.now.utc.iso8601
            payload = {
              'id' => id,
              'name' => name,
              'kind' => kind,
              'spec' => spec.to_h,
              'updated_at' => updated_at
            }
            content = "#{JSON.generate(payload)}\n"
            if content.bytesize > MAX_RECORD_BYTES
              raise LibraryError, "Preset record exceeds maximum size of #{MAX_RECORD_BYTES} bytes."
            end

            atomic_write(path, content, label: "#{kind} preset '#{name}'")
            { id: id, name: name, kind: kind, spec: spec, updated_at: updated_at }
          end

          def delete_file!(path)
            File.delete(path)
          rescue Errno::ENOENT
            raise
          rescue SystemCallError, IOError => e
            raise LibraryError, "Unable to delete preset file: #{e.message}"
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

          def import_entries(kind, entries, label, mode, summary, index)
            entries.each_with_index do |entry, position|
              begin
                name, spec = parse_bundle_entry(kind, entry)
                if index[:names].key?(name)
                  handle_conflict(kind, name, spec, mode, summary, index)
                else
                  persist_import_record!(kind, name, spec, summary, index, :imported)
                end
              rescue LibraryError => e
                summary[:errors] << "#{label}[#{position}]: #{e.message}"
              end
            end
          end

          def handle_conflict(kind, name, spec, mode, summary, index)
            case mode
            when 'skip'
              summary[:skipped] += 1
            when 'overwrite'
              existing_id = index[:names][name]
              dir = ensure_kind_dir!(kind)
              record = write_record(kind, name, spec, existing_id, dir: dir)
              index_record!(index, record[:id], record[:name])
              summary[:overwritten] += 1
            when 'rename'
              renamed = next_available_name(name, index)
              persist_import_record!(kind, renamed, spec, summary, index, :renamed)
            end
          end

          def persist_import_record!(kind, name, spec, summary, index, counter)
            dir = ensure_kind_dir!(kind)
            id = allocate_id(kind, name, dir: dir, index: index)
            record = write_record(kind, name, spec, id, dir: dir)
            index_record!(index, record[:id], record[:name])
            summary[counter] += 1
          end

          def next_available_name(original, index)
            cache = index[:next_suffix_by_base]
            number = 2
            first_key = nil
            loop do
              suffix = " (#{number})"
              base = original[0, MAX_NAME_LENGTH - suffix.length].rstrip
              # Longer suffixes can merge distinct prefixes without exhausting their shorter suffixes.
              key = [base, suffix.length]
              first_key ||= key
              cached = cache[key]
              if cached && cached > number
                number = cached
                next
              end

              candidate = "#{base}#{suffix}"
              number += 1
              cache[key] = number
              next if index[:names].key?(candidate)

              cache[first_key] = number
              return candidate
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

            validate_raw_derived_name!(kind, raw_spec)
            if explicit_name.nil?
              spec = coerce_spec(kind, raw_spec)
              name = derive_name(kind, spec)
            else
              name = normalize_name(explicit_name)
              spec = coerce_spec(kind, raw_spec)
            end
            [name, spec]
          end

          def validate_raw_derived_name!(kind, raw_spec)
            key_name = kind == 'profile' ? 'profile_name' : 'assembly_name'
            raw_spec.each do |key, value|
              next unless key.is_a?(String) || key.is_a?(Symbol)
              next unless key.to_s == key_name
              next unless value.is_a?(String)

              candidate = value.dup
              if candidate.encoding == Encoding::BINARY
                candidate = candidate.force_encoding(Encoding::UTF_8)
              end
              next unless candidate.valid_encoding?

              candidate = candidate.encode(Encoding::UTF_8) unless candidate.encoding == Encoding::UTF_8
              if candidate.match?(/[\x00-\x1f\x7f]/)
                raise LibraryError, 'Preset name must not contain control characters.'
              end
            rescue EncodingError
              next
            end
          end

          def derive_name(kind, spec)
            raw = kind == 'profile' ? spec.profile_name : spec.assembly_name
            candidate = raw.to_s
            if candidate.match?(/[\x00-\x1f\x7f]/)
              return normalize_name(candidate)
            end

            candidate = candidate.strip
            if candidate.empty?
              candidate = kind == 'profile' ? 'Imported Profile' : 'Imported Assembly'
            end
            normalize_name(candidate)
          end

          def read_limited_file(path, limit, label:)
            lstat = begin
              File.lstat(path)
            rescue Errno::ENOENT
              raise CorruptPresetError, "#{label} not found: #{path}"
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to inspect #{label}: #{e.message}"
            end
            raise CorruptPresetError, "#{label} must not be a symlink." if lstat.symlink?
            raise CorruptPresetError, "#{label} must be a regular file." unless lstat.file?

            begin
              File.open(path, 'rb') do |file|
                stat = file.stat
                raise CorruptPresetError, "#{label} must be a regular file." unless stat.file?
                if stat.size > limit
                  raise CorruptPresetError, "#{label} exceeds maximum size of #{limit} bytes."
                end

                data = file.read(limit + 1) || ''
                if data.bytesize > limit
                  raise CorruptPresetError, "#{label} exceeds maximum size of #{limit} bytes."
                end

                content = data.force_encoding(Encoding::UTF_8)
                raise CorruptPresetError, "#{label} is not valid UTF-8." unless content.valid_encoding?

                content
              end
            rescue CorruptPresetError
              raise
            rescue LibraryError
              raise
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to read #{label}: #{e.message}"
            end
          end

          def atomic_write(path, content, label:)
            dir = File.dirname(path)
            tmp_path = nil
            file = nil
            begin
              FileUtils.mkdir_p(dir)
              tmp_path, file = create_temp_file(dir, File.basename(path))
              file.write(content)
              file.flush
              file.fsync
              file.close
              file = nil
              File.rename(tmp_path, path)
              tmp_path = nil
            rescue LibraryError
              raise
            rescue SystemCallError, IOError => e
              raise LibraryError, "Unable to write #{label}: #{e.message}"
            ensure
              close_quietly(file)
              delete_quietly(tmp_path)
            end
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

          def close_quietly(file)
            file.close if file && !file.closed?
          rescue IOError, SystemCallError
            nil
          end

          def delete_quietly(path)
            return if path.nil?
            return unless File.exist?(path) || File.symlink?(path)

            File.delete(path)
          rescue SystemCallError, IOError
            nil
          end
        end
      end
    end
  end
end
