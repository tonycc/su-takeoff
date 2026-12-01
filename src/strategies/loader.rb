require 'json'

module SuTakeoff
  module Strategies
    # 从 data/strategies.json 加载用户自定义策略变体。
    #
    # 每个 entry 形如：
    #   { "<name>": {
    #       "base_strategy": "solid_linear",
    #       "match_rules": { ... }
    #     }
    #   }
    #
    # 复用 base_strategy 的 aggregate / emit_from_container 实现（同 class），
    # 但用自定义的 name 和 match_rules（通过公开的 keyword 构造注入）。
    #
    # 注意：组件名不再参与计量方式判定（策略自动匹配已删除），计量与汇总只使用默认
    # 策略和固定名称的策略。match_rules 仅在变体暴露 compute_length 时，用于为
    # :length 容器挑选专用长度算法；内置策略都没有 compute_length，因此当前通过
    # 本文件加载的变体不会影响任何算量结果，加载时会给出警告。
    module Loader
      def self.load_from_file!(path)
        return unless File.exist?(path)
        data = JSON.parse(File.read(path))
        unless data.is_a?(Hash)
          warn "[SuTakeoff::Strategies::Loader] root must be an object for #{path}"
          return
        end
        data.each do |name, spec|
          unless spec.is_a?(Hash)
            warn "[SuTakeoff::Strategies::Loader] skipped #{name.inspect}: spec must be an object"
            next
          end
          base = Registry.get(spec['base_strategy']&.to_sym)
          next unless base  # 静默跳过无效引用
          raw_rules = spec['match_rules'] || {}
          unless raw_rules.is_a?(Hash)
            warn "[SuTakeoff::Strategies::Loader] skipped #{name.inspect}: match_rules must be an object"
            next
          end
          begin
            rules = symbolize_keys(raw_rules)
            variant = build_variant(base, name.to_s.to_sym, rules)
            Registry.register(variant)
            warn_inert_variant(name, variant)
          rescue RegexpError, ArgumentError => e
            warn "[SuTakeoff::Strategies::Loader] skipped #{name.inspect}: #{e.message}"
          end
        end
      rescue JSON::ParserError => e
        warn "[SuTakeoff::Strategies::Loader] JSON parse failed for #{path}: #{e.message}"
      end

      # 旧版「按组件名自动匹配」配置升级后会静默失效，这里显式提示用户改用标签或图层规则。
      def self.warn_inert_variant(name, variant)
        return if variant.match_rules.empty? || variant.respond_to?(:compute_length)

        warn "[SuTakeoff::Strategies::Loader] #{name.inspect}: 按组件名匹配计量方式已移除，" \
             'match_rules 不再影响算量结果，请改用算量标签或图层规则'
      end

      def self.build_variant(base, new_name, new_rules)
        base.class.new(name: new_name, match_rules: new_rules)
      end

      def self.symbolize_keys(hash)
        hash.each_with_object({}) do |(k, v), out|
          out[k.to_sym] = v
        end
      end
    end
  end
end
