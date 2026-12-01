require_relative 'test_helper'
require 'src/strategies/loader'
require 'tempfile'
require 'json'

module SuTakeoff
  class TestStrategiesLoader < Minitest::Test
    def setup
      Strategies::Registry.reset!
      Strategies::Builtin.register_all!
    end

    def teardown
      Strategies::Registry.reset!
      Strategies::Builtin.register_all!
      strategies_json = File.join(File.expand_path('..', __dir__), 'data', 'strategies.json')
      Strategies::Loader.load_from_file!(strategies_json)
    end

    def test_loads_variant_from_json
      Tempfile.create(['strategies', '.json']) do |f|
        f.write(JSON.generate({
          'my_skirting' => {
            'base_strategy' => 'solid_linear',
            'match_rules' => {
              'definition_name_includes' => ['踢脚']
            }
          }
        }))
        f.close
        Strategies::Loader.load_from_file!(f.path)
        loaded = Strategies::Registry.get(:my_skirting)
        refute_nil loaded
        assert_equal :length, loaded.method
        assert_equal :my_skirting, loaded.name
        assert_equal ['踢脚'], loaded.match_rules[:definition_name_includes]
        assert_kind_of Strategies::SolidLinear, loaded
      end
    end

    def test_silently_skips_invalid_base_strategy
      Tempfile.create(['strategies', '.json']) do |f|
        f.write(JSON.generate({
          'bad' => { 'base_strategy' => 'nonexistent', 'match_rules' => {} }
        }))
        f.close
        Strategies::Loader.load_from_file!(f.path)
        assert_nil Strategies::Registry.get(:bad)
      end
    end

    def test_missing_file_does_not_crash
      Strategies::Loader.load_from_file!('/tmp/nonexistent_strategies.json')
      assert true
    end

    def test_malformed_json_warns_and_does_not_crash
      Tempfile.create(['strategies', '.json']) do |f|
        f.write('{ bad json')
        f.close
        _, err = capture_io { Strategies::Loader.load_from_file!(f.path) }
        assert_match(/JSON parse failed/, err)
      end
    end

    def test_wrong_shape_and_invalid_regexp_are_skipped_without_crashing
      Tempfile.create(['strategies', '.json']) do |f|
        f.write(JSON.generate({
          'wrong_shape' => [],
          'bad_pattern' => {
            'base_strategy' => 'solid_linear',
            'match_rules' => { 'definition_name_pattern' => '[' }
          }
        }))
        f.close

        _, err = capture_io { Strategies::Loader.load_from_file!(f.path) }

        assert_nil Strategies::Registry.get(:wrong_shape)
        assert_nil Strategies::Registry.get(:bad_pattern)
        assert_match(/skipped/, err)
      end
    end

    def test_loaded_variant_uses_base_aggregate_logic
      Tempfile.create(['strategies', '.json']) do |f|
        f.write(JSON.generate({
          'custom_linear' => {
            'base_strategy' => 'solid_linear',
            'match_rules' => { 'layer' => ['CustomLayer'] }
          }
        }))
        f.close
        Strategies::Loader.load_from_file!(f.path)
        variant = Strategies::Registry.get(:custom_linear)
        item = ScanItem.linear_solid(
          face_id: 1, su_material: 'x', length: 3.5,
          layer_name: 'L0', component_path: ['R'], component_path_ids: [1]
        )
        assert_in_delta 3.5, variant.aggregate([item], {}), 0.001
      end
    end

    def test_variant_construction_is_public_api_not_instance_variable_set
      # 验证公开构造路径可用，不再依赖反射
      manual = Strategies::SolidLinear.new(
        name: :manual_test, match_rules: { definition_name_includes: ['xyz'] }
      )
      assert_equal :manual_test, manual.name
      assert_equal :length, manual.method
      assert_equal 'm', manual.default_unit
      assert_equal ['xyz'], manual.match_rules[:definition_name_includes]
    end

    def test_loaded_variant_match_rules_work
      Tempfile.create(['strategies', '.json']) do |f|
        f.write(JSON.generate({
          'custom' => {
            'base_strategy' => 'solid_linear',
            'match_rules' => {
              'definition_name_includes' => ['XX']
            }
          }
        }))
        f.close
        Strategies::Loader.load_from_file!(f.path)
        variant = Strategies::Registry.get(:custom)
        item = ScanItem.face(
          face_id: 1, su_material: 'x', area: 1, normal: [0,0,1],
          width: 1, height: 1, layer_name: 'L', component_path: ['R'], component_path_ids: [1]
        )
        assert variant.matches?(item, definition_name: 'XX-001')
        refute variant.matches?(item, definition_name: 'YY')
      end
    end

    def test_warns_that_name_based_match_rules_no_longer_affect_results
      Tempfile.create(['strategies', '.json']) do |f|
        f.write(JSON.generate({
          'brick_wall' => {
            'base_strategy' => 'solid_volume',
            'match_rules' => { 'definition_name_includes' => ['砖墙'] }
          }
        }))
        f.close

        _out, err = capture_io { Strategies::Loader.load_from_file!(f.path) }

        assert_match(/brick_wall/, err)
        assert_match(/按组件名匹配计量方式已移除/, err)
        refute_nil Strategies::Registry.get(:brick_wall)
      end
    end

    def test_variant_without_match_rules_loads_silently
      Tempfile.create(['strategies', '.json']) do |f|
        f.write(JSON.generate({ 'plain' => { 'base_strategy' => 'solid_count' } }))
        f.close

        _out, err = capture_io { Strategies::Loader.load_from_file!(f.path) }

        assert_empty err
        refute_nil Strategies::Registry.get(:plain)
      end
    end
  end
end
