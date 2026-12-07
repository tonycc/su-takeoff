require 'test_helper'

class TestConfigDefaults < Minitest::Test
  CD = SuTakeoff::ConfigDefaults

  def test_base_config_gets_builtin_tag_defs
    config = CD.normalize!(CD.base_config)
    assert_equal CD::DEFAULT_TAG_DEFS, config['tag_defs']
    assert_equal true, config['heuristics_enabled']
  end

  def test_missing_or_null_tag_defs_gets_defaults
    assert_equal CD::DEFAULT_TAG_DEFS, CD.normalize!({})['tag_defs']
    assert_equal CD::DEFAULT_TAG_DEFS, CD.normalize!({ 'tag_defs' => nil })['tag_defs']
  end

  def test_user_cleared_tag_defs_stays_empty
    config = CD.normalize!({ 'tag_defs' => {} })
    assert_equal({}, config['tag_defs'])
  end

  def test_existing_tag_defs_kept
    config = CD.normalize!({ 'tag_defs' => { '自定义' => 'area' } })
    assert_equal({ '自定义' => 'area' }, config['tag_defs'])
  end

  def test_legacy_layer_rules_migrate_to_tag_defs
    config = CD.normalize!({ 'layer_rules' => { '踢脚线' => 'length' } })
    assert_equal({ '踢脚线' => 'length' }, config['tag_defs'])
  end

  def test_defaults_are_not_shared_mutable_state
    config = CD.normalize!({})
    config['tag_defs']['新标签'] = 'area'
    refute CD::DEFAULT_TAG_DEFS.key?('新标签')
    refute CD.normalize!({})['tag_defs'].key?('新标签')
  end

  def test_heuristics_false_preserved
    assert_equal false, CD.normalize!({ 'heuristics_enabled' => false })['heuristics_enabled']
  end
end
