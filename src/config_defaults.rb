# src/config_defaults.rb
# 插件配置的出厂默认值与规范化（无 SU 依赖，可单元测试）。
module SuTakeoff
  module ConfigDefaults
    # 内置算量标签。仅在配置中完全没有 tag_defs 时使用；
    # 用户把标签删光后保存的 {} 视为有意清空，不再回填。
    DEFAULT_TAG_DEFS = {
      '按长度' => 'length',
      '按体积' => 'volume',
      '按面积' => 'area',
      '按个数' => 'count',
      '按长度+个数' => 'length+count'
    }.freeze

    module_function

    # 未加载任何配置时的基础配置。不含 tag_defs，交由 normalize! 决定默认值。
    def base_config
      {
        'component_category_units' => [],
        'layer_rules' => {},
        'heuristics_enabled' => true
      }
    end

    def default_tag_defs
      DEFAULT_TAG_DEFS.dup
    end

    # 就地补齐缺省字段并返回 config。
    def normalize!(config)
      config['component_category_units'] ||= []
      config['layer_rules'] ||= {}
      if config['tag_defs'].nil?
        layer_rules = config['layer_rules']
        # 旧配置迁移：有图层规则但没有标签定义时，沿用图层规则作为初始标签
        config['tag_defs'] =
          layer_rules.is_a?(Hash) && !layer_rules.empty? ? layer_rules.dup : default_tag_defs
      end
      config['heuristics_enabled'] = true if config['heuristics_enabled'].nil?
      config
    end
  end
end
