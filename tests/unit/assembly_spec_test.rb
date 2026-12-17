# frozen_string_literal: true

require 'minitest/autorun'
require 'json'

unless defined?(Sketchup::Group)
  module Sketchup
    class Group
      attr_reader :dictionaries

      def initialize(valid: true)
        @valid = valid
        @dictionaries = {}
      end

      def valid?
        @valid
      end

      def attribute_dictionary(name, create = false)
        return @dictionaries[name] if @dictionaries.key?(name)
        return nil unless create

        @dictionaries[name] = {}
      end
    end
  end
end

src_root = File.expand_path('../../src', __dir__)
$LOAD_PATH.unshift(src_root) unless $LOAD_PATH.include?(src_root)

require 'dev_profile_assembly/core/schema/profile_spec'
require 'dev_profile_assembly/core/schema/assembly_spec'
require 'dev_profile_assembly/core/schema/attribute_store'

class AssemblySpecAndAttributeStoreTest < Minitest::Test
  AssemblySpec = DevName::ProfileAssembly::Core::Schema::AssemblySpec
  ProfileMemberSpec = DevName::ProfileAssembly::Core::Schema::ProfileMemberSpec
  ComponentMemberSpec = DevName::ProfileAssembly::Core::Schema::ComponentMemberSpec
  SpanMemberSpec = DevName::ProfileAssembly::Core::Schema::SpanMemberSpec
  ProfileSpec = DevName::ProfileAssembly::Core::Schema::ProfileSpec
  AttributeStore = DevName::ProfileAssembly::Core::Schema::AttributeStore
  ValidationError = AssemblySpec::ValidationError

  FakeCoord = Struct.new(:inches) do
    def to_mm
      inches * 25.4
    end
  end

  FakePoint3d = Struct.new(:x, :y, :z)

  def point_mm(x_mm, y_mm, z_mm)
    FakePoint3d.new(FakeCoord.new(x_mm / 25.4), FakeCoord.new(y_mm / 25.4), FakeCoord.new(z_mm / 25.4))
  end

  def valid_base_assembly
    AssemblySpec.preset('simple_railing')
  end

  def test_all_presets_validate_and_round_trip_json
    %w[simple_railing fence_panel curb_guardrail].each do |preset_name|
      spec = AssemblySpec.preset(preset_name)
      assert spec.valid?, "Expected preset #{preset_name} to be valid"
      restored = AssemblySpec.from_json(spec.to_json)
      assert_equal spec.to_h, restored.to_h, "JSON round-trip mismatch for #{preset_name}"
    end
  end

  def test_unknown_preset_raises_validation_error
    assert_raises(ValidationError) { AssemblySpec.preset('nonexistent_preset') }
  end

  def test_defensive_immutability_on_member_arrays
    spec = valid_base_assembly
    orig_count = spec.profile_members.size
    spec.profile_members << ProfileMemberSpec.new
    spec.component_members.clear
    spec.span_members.clear

    assert_equal orig_count, spec.profile_members.size
    refute_empty spec.component_members
    refute_empty spec.span_members
  end

  def test_rejects_unknown_keys_and_duplicate_symbol_string_keys
    assert_raises(ValidationError) do
      AssemblySpec.from_hash('assembly_name' => 'Bad', 'extra_field' => 1, 'profile_members' => [ProfileMemberSpec.new.to_h])
    end

    assert_raises(ValidationError) do
      ProfileMemberSpec.from_hash('member_name' => 'A', unknown_key: 123)
    end

    assert_raises(ValidationError) do
      ComponentMemberSpec.from_hash('member_name' => 'A', member_name: 'B')
    end

    assert_raises(ValidationError) do
      SpanMemberSpec.from_hash('member_name' => 'A', 'bogus' => true)
    end
  end

  def test_strict_boolean_validation_rejects_strings_and_integers
    ['false', 'true', 0, 1, nil].each do |bad_bool|
      assert_raises(ValidationError, "Expected #{bad_bool.inspect} to fail ProfileMemberSpec#enabled") do
        ProfileMemberSpec.from_hash('enabled' => bad_bool)
      end
      assert_raises(ValidationError, "Expected #{bad_bool.inspect} to fail ComponentMemberSpec#upright_z") do
        ComponentMemberSpec.from_hash('upright_z' => bad_bool)
      end
      assert_raises(ValidationError, "Expected #{bad_bool.inspect} to fail SpanMemberSpec#stepped_horizontal") do
        SpanMemberSpec.from_hash('stepped_horizontal' => bad_bool)
      end
    end
  end

  def test_strict_numeric_validation_rejects_nan_infinity_strings_and_out_of_range
    [Float::NAN, Float::INFINITY, -Float::INFINITY, nil, '100', true].each do |bad_num|
      assert_raises(ValidationError) { AssemblySpec.new(profile_members: [ProfileMemberSpec.new], soften_angle_deg: bad_num).validate! }
      assert_raises(ValidationError) { ComponentMemberSpec.new(width_mm: bad_num).validate! }
      assert_raises(ValidationError) { SpanMemberSpec.new(height_mm: bad_num).validate! }
    end

    assert_raises(ValidationError) { ProfileMemberSpec.new(start_setback_mm: -1.0).validate! }
    assert_raises(ValidationError) { ProfileMemberSpec.new(end_setback_mm: -0.5).validate! }
    assert_raises(ValidationError) { ComponentMemberSpec.new(width_mm: 0.0).validate! }
    assert_raises(ValidationError) { ComponentMemberSpec.new(spacing_mm: -10.0).validate! }
    assert_raises(ValidationError) { SpanMemberSpec.new(clear_gap_mm: -1.0).validate! }
    assert_raises(ValidationError) { SpanMemberSpec.new(width_mm: 0.0).validate! }
    assert_raises(ValidationError) { AssemblySpec.new(profile_members: [ProfileMemberSpec.new], soften_angle_deg: -1.0).validate! }
    assert_raises(ValidationError) { AssemblySpec.new(profile_members: [ProfileMemberSpec.new], soften_angle_deg: 181.0).validate! }
  end

  def test_member_domain_constraints_and_cross_references
    assert_raises(ValidationError) do
      ComponentMemberSpec.new(source_type: 'definition', definition_name: '').validate!
    end
    assert_raises(ValidationError) do
      ComponentMemberSpec.new(source_type: 'invalid_source').validate!
    end
    assert_raises(ValidationError) do
      ComponentMemberSpec.new(spacing_mode: 'invalid_mode').validate!
    end
    assert_raises(ValidationError) do
      SpanMemberSpec.new(span_type: 'custom_profile', profile_spec: nil).validate!
    end
    custom_span = SpanMemberSpec.new(span_type: 'custom_profile', profile_spec: ProfileSpec.new)
    assert custom_span.valid?

    assert_raises(ValidationError) do
      AssemblySpec.new(profile_members: [ProfileMemberSpec.new(enabled: false)]).validate!
    end

    assert_raises(ValidationError) do
      AssemblySpec.new(
        component_members: [
          ComponentMemberSpec.new(member_name: 'Post'),
          ComponentMemberSpec.new(member_name: 'Post')
        ]
      ).validate!
    end

    assert_raises(ValidationError) do
      AssemblySpec.new(
        component_members: [ComponentMemberSpec.new(member_name: 'Post')],
        span_members: [SpanMemberSpec.new(source_component_member: 'MissingPost')]
      ).validate!
    end

    assert_raises(ValidationError) do
      AssemblySpec.new(
        component_members: [ComponentMemberSpec.new(member_name: 'Post', enabled: false)],
        span_members: [SpanMemberSpec.new(enabled: true, source_component_member: 'Post')]
      ).validate!
    end
  end

  def test_rejects_invalid_utf8_and_invalid_json_escapes
    bad_utf8 = (+"\xFF\xFE").force_encoding(Encoding::BINARY)
    assert_raises(ValidationError) { AssemblySpec.new(assembly_name: bad_utf8, profile_members: [ProfileMemberSpec.new]) }
    assert_raises(ValidationError) { AssemblySpec.from_json('{"assembly_name":"bad\\q","profile_members":[]}') }
  end

  def test_attribute_store_v1_and_v2_coexistence_and_corruption_guards
    pts = [point_mm(0.0, 0.0, 0.0), point_mm(1000.0, 0.0, 0.0), point_mm(1000.0, 1000.0, 0.0)]

    v1_group = Sketchup::Group.new
    AttributeStore.save(v1_group, ProfileSpec.new, pts, closed: false)
    assert AttributeStore.profile_assembly?(v1_group)
    refute AttributeStore.assembly_group?(v1_group)
    assert_nil AttributeStore.load_assembly(v1_group)
    v1_loaded = AttributeStore.load_any(v1_group)
    assert_equal '1.0', v1_loaded[:schema_version]
    assert_instance_of ProfileSpec, v1_loaded[:profile_spec]

    v2_group = Sketchup::Group.new
    spec = valid_base_assembly
    AttributeStore.save_assembly(v2_group, spec, pts, closed: false)
    assert AttributeStore.assembly_group?(v2_group)
    refute AttributeStore.profile_assembly?(v2_group)
    assert_nil AttributeStore.load(v2_group)
    v2_loaded = AttributeStore.load_any(v2_group)
    assert_equal '2.0', v2_loaded[:schema_version]
    assert_equal 'assembly', v2_loaded[:kind]
    assert_equal spec.to_h, v2_loaded[:assembly_spec].to_h

    # Corrupted JSON & too-close path points return nil safely
    v2_group.attribute_dictionary(AttributeStore::DICTIONARY_NAME)['assembly_json'] = '{corrupt'
    assert_nil AttributeStore.load_assembly(v2_group)
    assert_nil AttributeStore.load_any(v2_group)

    AttributeStore.save_assembly(v2_group, spec, pts, closed: false)
    v2_group.attribute_dictionary(AttributeStore::DICTIONARY_NAME)['path_points_mm'] = JSON.generate([[0.0, 0.0, 0.0], [0.02, 0.0, 0.0]])
    assert_nil AttributeStore.load_assembly(v2_group)

    AttributeStore.save_assembly(v2_group, spec, pts, closed: false)
    v2_group.attribute_dictionary(AttributeStore::DICTIONARY_NAME)['closed'] = 'false'
    assert_nil AttributeStore.load_assembly(v2_group)
  end
end
