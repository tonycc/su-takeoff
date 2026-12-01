# src/api/project_binding.rb
require 'json'
require 'securerandom'
require 'time'

module SuTakeoff
  module Api
    class ProjectBinding
      DICT_NAME = 'su_takeoff_cloud'.freeze
      KEY = 'binding'.freeze

      ATTRIBUTES = %w[
        project_id
        project_code
        project_name
        model_key
        last_payload_hash
        last_idempotency_key
        last_sheet_id
        last_model_version_id
        last_synced_at
      ].freeze

      # 最近同步结果属于某个具体平台项目，换绑/解绑后必须清空，避免把旧项目的算量单显示成当前项目的。
      SYNC_ATTRIBUTES = %w[
        last_payload_hash
        last_idempotency_key
        last_sheet_id
        last_model_version_id
        last_synced_at
      ].freeze

      attr_reader(*ATTRIBUTES.map(&:to_sym))

      def self.load(model, dict_name: DICT_NAME)
        new(model: model, dict_name: dict_name).tap(&:load!)
      end

      def initialize(model:, dict_name: DICT_NAME, uuid_generator: -> { SecureRandom.uuid },
                     time_source: -> { Time.now })
        @model = model
        @dict_name = dict_name
        @uuid_generator = uuid_generator
        @time_source = time_source
        reset!
      end

      def load!
        data = read_hash
        ATTRIBUTES.each do |key|
          instance_variable_set("@#{key}", data[key])
        end
        missing_model_key = @model_key.nil? || @model_key.to_s.empty?
        ensure_model_key!
        save! if missing_model_key
        self
      end

      def update_project!(project_id: nil, project_code:, project_name:)
        new_id = project_id.to_s.strip
        new_id = nil if new_id.empty?
        new_code = project_code.to_s.strip
        clear_sync! if project_changed?(new_id, new_code)
        @project_id = new_id
        @project_code = new_code
        @project_name = project_name.to_s.strip
        save!
      end

      # 解绑：清空项目与同步记录，保留 model_key（模型身份不随项目变化）。
      def clear_project!
        @project_id = nil
        @project_code = nil
        @project_name = nil
        clear_sync!
        save!
      end

      def mark_synced!(payload_hash:, idempotency_key:, sheet_id:, model_version_id:)
        @last_payload_hash = payload_hash
        @last_idempotency_key = idempotency_key
        @last_sheet_id = sheet_id
        @last_model_version_id = model_version_id
        @last_synced_at = @time_source.call.iso8601
        save!
      end

      # 推送在后台线程执行，期间用户可能换绑或解绑。推送完成时先从模型重新读取绑定，
      # 只有仍是推送时的项目才写入同步结果；否则放弃写入，避免用推送开始时的旧对象
      # 覆盖用户的新绑定。返回是否写入。
      def mark_synced_if_unchanged!(payload_hash:, idempotency_key:, sheet_id:, model_version_id:)
        pushed_id = @project_id.to_s.strip
        pushed_code = @project_code.to_s.strip
        load!
        same = @project_code.to_s.strip == pushed_code &&
               (pushed_id.empty? || @project_id.to_s.strip == pushed_id)
        return false unless same

        mark_synced!(payload_hash: payload_hash, idempotency_key: idempotency_key,
                     sheet_id: sheet_id, model_version_id: model_version_id)
        true
      end

      def ensure_model_key!
        @model_key = @uuid_generator.call if @model_key.nil? || @model_key.to_s.empty?
        @model_key
      end

      def valid_project?
        !@project_code.to_s.strip.empty? && !@project_name.to_s.strip.empty?
      end

      def to_h
        ATTRIBUTES.each_with_object({}) do |key, memo|
          value = public_send(key)
          memo[key] = value unless value.nil?
        end
      end

      def save!
        dict = @model.attribute_dictionary(@dict_name, true)
        dict[KEY] = JSON.generate(to_h)
        self
      end

      private

      def project_changed?(new_id, new_code)
        old_id = @project_id.to_s.strip
        old_code = @project_code.to_s.strip
        return false if old_id.empty? && old_code.empty?
        # 旧版绑定只存编号：编号相同视为同一项目（补齐 ID），保留同步记录。
        return old_id != new_id.to_s if !old_id.empty? && new_id

        old_code != new_code
      end

      def clear_sync!
        SYNC_ATTRIBUTES.each { |key| instance_variable_set("@#{key}", nil) }
      end

      def reset!
        ATTRIBUTES.each do |key|
          instance_variable_set("@#{key}", nil)
        end
      end

      def read_hash
        dict = @model.attribute_dictionary(@dict_name, false)
        return {} unless dict && dict[KEY]

        parsed = JSON.parse(dict[KEY])
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        {}
      end
    end
  end
end
