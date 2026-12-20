# frozen_string_literal: true

require 'fileutils'
require 'pathname'
require 'ripper'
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
        MAIN_ENTRIES = %w[dev_profile_assembly/main.rb dev_profile_assembly/main.rbe].freeze
        OUTPUT_TEMPLATE = 'dev_profile_assembly-v%<version>s.rbz'
        TEXT_EXTENSIONS = %w[.rb .html .svg .css .js .json .txt .md].freeze
        ALLOWED_ROOT_REQUIRES = %w[sketchup.rb extensions.rb].freeze
        ALLOWED_METADATA_ATTRIBUTES = %w[version description creator copyright name].freeze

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
            seen_folded_names = Set.new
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
              unless seen_folded_names.add?(name.downcase)
                raise VerificationError, "Duplicate ZIP entry (case-insensitive): #{name}"
              end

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
            unless MAIN_ENTRIES.any? { |main_entry| seen_names.include?(main_entry) }
              raise VerificationError,
                    "Archive is missing support entry point #{MAIN_ENTRIES.first}"
            end

            entries
          end

          # Build raw ZIP bytes from an array of { name:, data: } entries.
          def build_archive(entries)
            raise PreflightError, 'No entries to package' if entries.empty?
            raise PreflightError, 'Too many entries for ZIP format' if entries.size > MAX_UINT16

            local_data = String.new(encoding: Encoding::BINARY)
            central_data = String.new(encoding: Encoding::BINARY)
            seen_folded_names = Set.new

            entries.each do |entry|
              name = entry[:name].to_s
              validate_entry_name!(name)
              unless seen_folded_names.add?(name.downcase)
                raise PreflightError, "Duplicate ZIP entry (case-insensitive): #{name}"
              end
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

            seen_folded_names = Set.new
            entries = files.map do |file|
              rel = Pathname.new(file).relative_path_from(Pathname.new(root)).to_s.tr('\\', '/')
              validate_source_path!(rel)
              zip_name = map_entry_name(rel)
              unless seen_folded_names.add?(zip_name.downcase)
                raise PreflightError, "Case-insensitive duplicate source entry: #{rel}"
              end

              raw_data = File.binread(file)
              {
                name: zip_name,
                data: normalize_entry_data(zip_name, raw_data),
                source_rel: rel
              }
            end

            root_entry = entries.find { |entry| entry[:name] == ROOT_FILE }
            raise PreflightError, "Missing root file src/#{ROOT_FILE}" if root_entry.nil?

            unless MAIN_ENTRIES.any? { |main_entry| entries.any? { |entry| entry[:name] == main_entry } }
              raise PreflightError, "Missing support entry point src/#{MAIN_ENTRIES.first}"
            end

            audit_root_entry!(root_entry, entries)
            entries.each do |entry|
              audit_ruby_entry!(entry) if entry[:name].downcase.end_with?('.rb')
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

          def normalize_entry_data(zip_name, raw_data)
            return raw_data unless TEXT_EXTENSIONS.include?(File.extname(zip_name).downcase)

            raw_data.gsub("\r\n", "\n")
          end

          def forbidden_path_reason(path)
            segments = path.split('/')
            bad_segment = segments.find do |segment|
              FORBIDDEN_PATH_SEGMENTS.any? { |forbidden| forbidden.casecmp?(segment) }
            end
            return "forbidden path segment #{bad_segment}" if bad_segment

            basename = segments.last.to_s
            bad_basename = FORBIDDEN_BASENAMES.find { |name| name.casecmp?(basename) }
            return "forbidden file #{bad_basename}" if bad_basename

            ext = File.extname(basename).downcase
            return "forbidden extension #{ext}" if FORBIDDEN_EXTENSIONS.include?(ext)

            nil
          end

          def validate_source_path!(rel)
            reason = forbidden_path_reason(rel)
            raise PreflightError, "Forbidden #{reason} in src/: #{rel}" if reason
          end

          def map_entry_name(rel)
            return ROOT_FILE if rel == ROOT_FILE
            return rel if rel.start_with?("#{SUPPORT_DIR}/")

            raise PreflightError,
                  "Unexpected file outside #{SUPPORT_DIR}/: #{rel}"
          end

          def audit_root_entry!(entry, entries)
            sexp = parse_sexp!(entry)
            state = {
              extension_refs: Set.new,
              extension_assignments: 0,
              register_calls: 0,
              entry_names: entries.map { |packaged| packaged[:name] }.to_set
            }
            validate_root_statements!(
              program_statements(sexp), namespace: [], entry: entry, state: state
            )

            return unless state[:extension_assignments].zero? || state[:register_calls].zero?

            raise PreflightError,
                  "Root #{ROOT_FILE} must register a SketchupExtension"
          end

          def audit_ruby_entry!(entry)
            sexp = parse_sexp!(entry)
            validate_namespace_program!(sexp, entry)
            audit_sketchup_requires!(sexp, entry)
          end

          def parse_sexp!(entry)
            source = utf8_source(entry)
            sexp = Ripper.sexp(source)
            raise PreflightError, "#{entry[:name]} has Ruby syntax errors" if sexp.nil?

            sexp
          end

          def validate_root_statements!(statements, namespace:, entry:, state:)
            normalize_statements(statements).each do |stmt|
              next if void_stmt?(stmt)

              case stmt[0]
              when :module
                validate_root_module!(stmt, namespace, entry, state)
              when :command, :command_call, :method_add_arg
                validate_root_call_statement!(stmt, state)
              when :assign
                validate_root_assignment!(stmt, state)
              when :if, :unless
                validate_root_guard!(stmt, namespace, entry, state)
              else
                raise PreflightError,
                      "Root #{ROOT_FILE} contains non-registration logic: #{stmt[0]}"
              end
            end
          end

          def validate_root_module!(stmt, namespace, entry, state)
            const_name = constant_name(stmt[1])
            body_statements = bodystmt_statements(stmt[2])
            if namespace.empty? && const_name == 'DevName'
              validate_root_statements!(
                body_statements, namespace: ['DevName'], entry: entry, state: state
              )
            elsif namespace.empty? && const_name == 'DevName::ProfileAssembly'
              validate_root_statements!(
                body_statements, namespace: %w[DevName ProfileAssembly],
                entry: entry, state: state
              )
            elsif namespace == ['DevName'] && const_name == 'ProfileAssembly'
              validate_root_statements!(
                body_statements, namespace: %w[DevName ProfileAssembly],
                entry: entry, state: state
              )
            else
              raise PreflightError,
                    "Root #{ROOT_FILE} must use namespace DevName::ProfileAssembly"
            end
          end

          def validate_root_call_statement!(stmt, state)
            calls = collect_calls(stmt)
            if calls.empty?
              raise PreflightError, "Root #{ROOT_FILE} contains non-registration logic"
            end

            calls.each { |call| validate_root_call!(call, state) }
          end

          def validate_root_assignment!(stmt, state)
            lhs = stmt[1]
            rhs = stmt[2]
            calls = collect_calls(rhs)
            calls.each { |call| validate_root_call!(call, state) }

            case lhs[0]
            when :var_field, :const_path_field
              extension_call = extension_new_call_from_node(rhs)
              ref_name = assignment_ref_name(lhs)
              if extension_call.nil? || ref_name.nil?
                raise PreflightError,
                      "Root #{ROOT_FILE} contains non-registration logic: assignment"
              end
              validate_extension_support_path!(extension_call, state)
              state[:extension_refs] << ref_name
              state[:extension_assignments] += 1
            when :field
              receiver_name, attr_name = field_assignment_info(lhs)
              allowed = receiver_name &&
                        state[:extension_refs].include?(receiver_name) &&
                        ALLOWED_METADATA_ATTRIBUTES.include?(attr_name) &&
                        simple_root_value?(rhs)
              unless allowed
                raise PreflightError,
                      "Root #{ROOT_FILE} contains non-registration logic: field assignment"
              end
            else
              raise PreflightError,
                    "Root #{ROOT_FILE} contains non-registration logic: assignment"
            end
          end

          def validate_root_guard!(stmt, namespace, entry, state)
            condition_calls = collect_calls(stmt[1])
            unless condition_calls.any? do |call|
              call[:receiver].nil? && call[:name] == 'file_loaded?'
            end
              raise PreflightError, "Root #{ROOT_FILE} contains non-registration logic: guard"
            end

            condition_calls.each { |call| validate_root_call!(call, state) }
            validate_root_statements!(
              stmt[2], namespace: namespace, entry: entry, state: state
            )
            validate_root_statements!(
              stmt[3], namespace: namespace, entry: entry, state: state
            )
          end

          def validate_root_call!(call, state)
            receiver = call[:receiver]
            name = call[:name]
            if receiver.nil? && name == 'require'
              allowed = call[:args].size == 1 &&
                        ALLOWED_ROOT_REQUIRES.include?(literal_string(call[:args].first))
              return if allowed
            elsif receiver.nil? && %w[file_loaded file_loaded?].include?(name)
              return
            elsif receiver == 'SketchupExtension' && name == 'new'
              validate_extension_support_path!(call, state)
              return
            elsif receiver == 'Sketchup' && name == 'register_extension'
              ref_name = expression_ref_name(call[:args].first)
              unless ref_name && state[:extension_refs].include?(ref_name)
                raise PreflightError,
                      "Root #{ROOT_FILE} must register a SketchupExtension created by SketchupExtension.new"
              end
              state[:register_calls] += 1
              return
            end

            raise PreflightError,
                  "Root #{ROOT_FILE} contains non-registration logic: #{describe_call(call)}"
          end

          def validate_extension_support_path!(call, state)
            support_path = literal_string(call[:args][1])
            if support_path.nil? || support_path.empty?
              raise PreflightError,
                    "Root #{ROOT_FILE} must pass a literal support path to SketchupExtension.new"
            end
            if support_path.end_with?('.rb')
              raise PreflightError,
                    "Root #{ROOT_FILE} support path must omit .rb: #{support_path}"
            end

            candidates = ["#{support_path}.rb", "#{support_path}.rbe"]
            return if candidates.any? { |candidate| state[:entry_names].include?(candidate) }

            raise PreflightError,
                  "Root #{ROOT_FILE} support path not found in src/: #{support_path}"
          end

          def extension_new_call_from_node(node)
            return nil unless node.is_a?(Array)

            call = case node[0]
                   when :method_add_arg
                     call_from_callee(node[1], extract_call_args(node[2]))
                   when :command_call
                     call_from_receiver(node[1], node[3], extract_call_args(node[4]))
                   end
            return nil unless call
            return nil unless call[:receiver] == 'SketchupExtension' &&
                              call[:name] == 'new' && call[:args].size >= 2

            call
          end

          def assignment_ref_name(lhs)
            return nil unless lhs.is_a?(Array)

            case lhs[0]
            when :var_field
              token = lhs[1]
              return nil unless token.is_a?(Array) && token[1].is_a?(String)

              %i[@ident @const].include?(token[0]) ? token[1] : nil
            when :const_path_field
              left = constant_name(lhs[1])
              right = token_text(lhs[2])
              left && right ? "#{left}::#{right}" : nil
            end
          end

          def expression_ref_name(node)
            return nil unless node.is_a?(Array)

            case node[0]
            when :var_ref, :vcall
              token = node[1]
              return nil unless token.is_a?(Array) && token[1].is_a?(String)

              %i[@ident @const].include?(token[0]) ? token[1] : nil
            when :const_path_ref, :top_const_ref
              constant_name(node)
            end
          end

          def field_assignment_info(lhs)
            return [nil, nil] unless lhs.is_a?(Array) && lhs[0] == :field

            [expression_ref_name(lhs[1]), token_text(lhs[3])]
          end

          def simple_root_value?(node)
            return false unless node.is_a?(Array)

            %i[string_literal symbol_literal var_ref const_path_ref @int @float].include?(node[0])
          end

          def validate_namespace_program!(sexp, entry)
            seen_namespace = false
            normalize_statements(program_statements(sexp)).each do |stmt|
              next if void_stmt?(stmt)

              case stmt[0]
              when :command, :command_call, :method_add_arg
                next if top_level_require_statement?(stmt)

                raise PreflightError,
                      "#{entry[:name]} must be wrapped in module DevName::ProfileAssembly"
              when :module
                seen_namespace = true if validate_namespace_module!(stmt, entry)
              else
                raise PreflightError,
                      "#{entry[:name]} must be wrapped in module DevName::ProfileAssembly"
              end
            end

            return if seen_namespace

            raise PreflightError,
                  "#{entry[:name]} must be wrapped in module DevName::ProfileAssembly"
          end

          def validate_namespace_module!(stmt, entry)
            each_sexp_node(stmt[2]) do |node|
              next unless %i[module class].include?(node[0]) && absolute_constant?(node[1])

              raise PreflightError,
                    "#{entry[:name]} has an absolute declaration inside module DevName::ProfileAssembly"
            end

            const_name = constant_name(stmt[1])
            if const_name == 'DevName'
              nested_profile = false
              normalize_statements(bodystmt_statements(stmt[2])).each do |child|
                next if void_stmt?(child)

                if child[0] == :module && constant_name(child[1]) == 'ProfileAssembly'
                  nested_profile = true
                else
                  raise PreflightError,
                        "#{entry[:name]} has declarations outside module DevName::ProfileAssembly"
                end
              end
              unless nested_profile
                raise PreflightError,
                      "#{entry[:name]} must be wrapped in module DevName::ProfileAssembly"
              end

              true
            elsif const_name == 'DevName::ProfileAssembly'
              true
            else
              raise PreflightError,
                    "#{entry[:name]} must be wrapped in module DevName::ProfileAssembly"
            end
          end

          def top_level_require_statement?(stmt)
            calls = collect_calls(stmt)
            return false if calls.empty?

            calls.all? do |call|
              next false unless call[:receiver].nil? && call[:name] == 'require'

              value = literal_string(call[:args].first)
              !value.nil? && !value.empty?
            end
          end

          def audit_sketchup_requires!(sexp, entry)
            collect_calls(sexp).each do |call|
              next unless call[:receiver] == 'Sketchup' && call[:name] == 'require'

              call[:args].each do |arg|
                next unless string_literal_ends_with_rb?(arg)

                raise PreflightError,
                      "#{entry[:name]} uses Sketchup.require with a .rb extension"
              end
            end
          end

          def program_statements(sexp)
            sexp.is_a?(Array) && sexp[0] == :program ? normalize_statements(sexp[1]) : []
          end

          def bodystmt_statements(node)
            if node.is_a?(Array) && node[0] == :bodystmt
              normalize_statements(node[1]) +
                rescue_branch_statements(node[2]) +
                normalize_statements(node[3]) +
                ensure_branch_statements(node[4])
            else
              normalize_statements(node)
            end
          end

          def rescue_branch_statements(node)
            return [] if node.nil?

            if node.is_a?(Array) && node[0] == :rescue
              normalize_statements(node[3]) + rescue_branch_statements(node[4])
            else
              normalize_statements(node)
            end
          end

          def ensure_branch_statements(node)
            return [] if node.nil?

            if node.is_a?(Array) && node[0] == :ensure
              normalize_statements(node[1])
            else
              normalize_statements(node)
            end
          end

          def normalize_statements(node)
            return [] if node.nil?
            return [node] unless node.is_a?(Array)
            return [] if node.empty?
            return node if node.first.is_a?(Array)

            [node]
          end

          def void_stmt?(stmt)
            stmt.is_a?(Array) && stmt[0] == :void_stmt
          end

          def absolute_constant?(node)
            node = unwrap_parens(node)
            return false unless node.is_a?(Array)
            return absolute_constant?(node[1]) if %i[const_path_ref const_path_field].include?(node[0])

            %i[top_const_ref top_const_field].include?(node[0])
          end

          def constant_name(node)
            return nil unless node.is_a?(Array)

            case node[0]
            when :const_ref
              token_text(node[1])
            when :const_path_ref
              left = constant_name(node[1])
              right = token_text(node[2])
              left && right ? "#{left}::#{right}" : nil
            when :top_const_ref
              token_text(node[1])
            when :var_ref
              token = node[1]
              token.is_a?(Array) && token[0] == :@const ? token[1] : nil
            end
          end

          def collect_calls(node, calls = [])
            return calls unless node.is_a?(Array)

            case node[0]
            when :method_add_arg
              call = call_from_callee(node[1], extract_call_args(node[2]))
              calls << call if call
              collect_callee_receiver_calls(node[1], calls)
              collect_calls(node[2], calls)
            when :command_call
              call = call_from_receiver(node[1], node[3], extract_call_args(node[4]))
              calls << call if call
              collect_calls(node[1], calls)
              collect_calls(node[4], calls)
            when :command
              name = token_text(node[1])
              calls << { receiver: nil, name: name, args: extract_call_args(node[2]) } if name
              collect_calls(node[2], calls)
            when :method_add_block
              collect_calls(node[1], calls)
              collect_calls(node[2], calls)
            when :call
              call = call_from_callee(node, [])
              calls << call if call
              collect_callee_receiver_calls(node, calls)
            when :fcall, :vcall
              name = token_text(node[1])
              calls << { receiver: nil, name: name, args: [] } if name
            else
              node.each { |child| collect_calls(child, calls) if child.is_a?(Array) }
            end
            calls
          end

          def collect_callee_receiver_calls(callee, calls)
            return unless callee.is_a?(Array) && callee[0] == :call

            collect_calls(callee[1], calls)
          end

          def call_from_callee(callee, args)
            return nil unless callee.is_a?(Array)

            case callee[0]
            when :call
              call_from_receiver(callee[1], callee[3], args)
            when :fcall, :vcall
              name = token_text(callee[1])
              name ? { receiver: nil, name: name, args: args } : nil
            end
          end

          def call_from_receiver(receiver_node, method_token, args)
            name = token_text(method_token)
            return nil if name.nil?

            { receiver: receiver_label(receiver_node), name: name, args: args }
          end

          def unwrap_parens(node)
            # A parenthesized expression has the value of its last statement.
            while node.is_a?(Array) && node[0] == :paren
              node = normalize_statements(node[1]).last
            end
            node
          end

          def receiver_label(node)
            node = unwrap_parens(node)
            return nil unless node.is_a?(Array)

            case node[0]
            when :var_ref, :const_ref
              token = node[1]
              return nil unless token.is_a?(Array) && token[1].is_a?(String)

              %i[@const @ident].include?(token[0]) ? token[1] : nil
            when :const_path_ref, :top_const_ref
              constant_name(node)
            end
          end

          def extract_call_args(node)
            return [] if node.nil?
            return [node] unless node.is_a?(Array)

            case node[0]
            when :arg_paren
              extract_call_args(node[1])
            when :args_add_block, :args_add_star
              list = node[1]
              list.is_a?(Array) ? list : [list]
            when :args_forward
              []
            else
              [node]
            end
          end

          def literal_string(node)
            return nil unless node.is_a?(Array) && node[0] == :string_literal

            content = node[1]
            return '' if content.nil?
            return nil unless content.is_a?(Array) && content[0] == :string_content

            parts = content[1..] || []
            unless parts.all? { |part| part.is_a?(Array) && part[0] == :@tstring_content }
              return nil
            end

            parts.map { |part| part[1] }.join
          end

          def string_literal_ends_with_rb?(node)
            node = unwrap_parens(node)
            return false unless node.is_a?(Array) && node[0] == :string_literal

            content = node[1]
            return false unless content.is_a?(Array) && content[0] == :string_content

            parts = content[1..] || []
            if parts.all? { |part| part.is_a?(Array) && part[0] == :@tstring_content }
              return parts.map { |part| part[1] }.join.end_with?('.rb')
            end

            last_literal = parts.reverse.find do |part|
              part.is_a?(Array) && part[0] == :@tstring_content
            end
            !last_literal.nil? && last_literal[1].end_with?('.rb')
          end

          def token_text(token)
            token.is_a?(Array) && token[0].is_a?(Symbol) && token[1].is_a?(String) ? token[1] : nil
          end

          def describe_call(call)
            receiver = call[:receiver]
            receiver ? "#{receiver}.#{call[:name]}" : call[:name].to_s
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
            sexp = Ripper.sexp(source)
            if sexp.nil?
              raise PreflightError, "Unable to read extension version from #{ROOT_FILE}"
            end

            extension_refs = Set.new
            each_sexp_node(sexp) do |node|
              next unless node[0] == :assign

              ref_name = assignment_ref_name(node[1])
              next unless ref_name && extension_new_call_from_node(node[2])

              extension_refs << ref_name
            end

            versions = []
            each_sexp_node(sexp) do |node|
              next unless node[0] == :assign && node[1].is_a?(Array) && node[1][0] == :field

              receiver_name, attr_name = field_assignment_info(node[1])
              next unless attr_name == 'version' && extension_refs.include?(receiver_name)

              value = literal_string(node[2])
              versions << value.strip if value
            end

            version = versions.last
            if version.nil? || version.empty?
              raise PreflightError, "Unable to read extension version from #{ROOT_FILE}"
            end

            version
          end

          def each_sexp_node(node, &block)
            return unless node.is_a?(Array)

            yield node
            node.each do |child|
              each_sexp_node(child, &block) if child.is_a?(Array)
            end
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

            reason = forbidden_path_reason(name)
            raise VerificationError, "Forbidden #{reason} in ZIP: #{name}" if reason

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
            File.rename(temp_path, path)
            path
          ensure
            File.delete(temp_path) if temp_path && File.exist?(temp_path)
          end

          def allocate_temp_path(dir, basename)
            loop do
              candidate = File.join(
                dir, ".#{basename}.tmp-#{Process.pid}-#{rand(1_000_000_000)}"
              )
              return candidate unless File.exist?(candidate)
            end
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

            flags = fields[3]
            unless flags == UTF8_FLAG
              raise VerificationError, "Unsupported ZIP flags: 0x#{flags.to_s(16)}"
            end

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

            local_flags = fields[2]
            unless local_flags == UTF8_FLAG
              raise VerificationError, "Unsupported ZIP flags: 0x#{local_flags.to_s(16)}"
            end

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
