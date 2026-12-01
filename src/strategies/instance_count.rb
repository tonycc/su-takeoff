module SuTakeoff
  module Strategies
    # 整件计数（:count，非默认）：默认 :count 由 SolidCount 承担；
    # 保留注册，供 data/strategies.json 以 base_strategy="instance_count" 复用。
    class InstanceCount < Base
      def initialize(name: :instance_count, match_rules: {})
        super(name: name, method: :count, default_unit: '个', match_rules: match_rules)
      end

      def aggregate(items, _ctx)
        items.sum { |i| i.qty.to_f }
      end
    end
  end
end
