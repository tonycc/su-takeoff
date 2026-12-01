require_relative 'test_helper'

class TestProjectBinding < Minitest::Test
  class FakeModel
    def initialize
      @dicts = {}
    end

    def attribute_dictionary(name, create = false)
      return @dicts[name] if @dicts.key?(name)
      return nil unless create

      @dicts[name] = {}
    end
  end

  def test_load_generates_and_persists_model_key
    model = FakeModel.new
    binding = SuTakeoff::Api::ProjectBinding.new(
      model: model,
      uuid_generator: -> { 'model-uuid' }
    )

    binding.load!

    assert_equal 'model-uuid', binding.model_key
    saved = JSON.parse(model.attribute_dictionary('su_takeoff_cloud')['binding'])
    assert_equal 'model-uuid', saved['model_key']
  end

  def test_load_reuses_persisted_model_key
    model = FakeModel.new
    calls = 0
    generator = -> {
      calls += 1
      "model-uuid-#{calls}"
    }

    first = SuTakeoff::Api::ProjectBinding.new(model: model, uuid_generator: generator)
    first.load!
    second = SuTakeoff::Api::ProjectBinding.new(model: model, uuid_generator: generator)
    second.load!

    assert_equal 'model-uuid-1', first.model_key
    assert_equal 'model-uuid-1', second.model_key
    assert_equal 1, calls
  end

  def test_project_and_sync_result_roundtrip
    model = FakeModel.new
    binding = SuTakeoff::Api::ProjectBinding.new(
      model: model,
      uuid_generator: -> { 'model-uuid' },
      time_source: -> { Time.new(2026, 7, 27, 10, 30, 0, '+08:00') }
    )

    binding.load!
    binding.update_project!(project_id: ' project-1 ', project_code: ' XM-001 ', project_name: ' 样板房 ')
    binding.mark_synced!(
      payload_hash: 'hash',
      idempotency_key: 'su-v2-model-uuid-hash',
      sheet_id: 'sheet-1',
      model_version_id: 'version-1'
    )

    loaded = SuTakeoff::Api::ProjectBinding.load(model)
    assert_equal 'project-1', loaded.project_id
    assert_equal 'XM-001', loaded.project_code
    assert_equal '样板房', loaded.project_name
    assert_equal 'model-uuid', loaded.model_key
    assert_equal 'sheet-1', loaded.last_sheet_id
    assert_equal 'version-1', loaded.last_model_version_id
    assert_equal '2026-07-27T10:30:00+08:00', loaded.last_synced_at
  end

  def test_invalid_existing_json_is_ignored
    model = FakeModel.new
    model.attribute_dictionary('su_takeoff_cloud', true)['binding'] = '{'
    binding = SuTakeoff::Api::ProjectBinding.new(
      model: model,
      uuid_generator: -> { 'fresh-model-uuid' }
    )

    binding.load!

    assert_equal 'fresh-model-uuid', binding.model_key
    refute binding.valid_project?
  end

  def synced_binding(model)
    binding = SuTakeoff::Api::ProjectBinding.new(model: model, uuid_generator: -> { 'model-uuid' })
    binding.load!
    binding.update_project!(project_id: 'project-1', project_code: 'XM-001', project_name: '样板房')
    binding.mark_synced!(payload_hash: 'hash', idempotency_key: 'key', sheet_id: 'sheet-1', model_version_id: 'v1')
    binding
  end

  def test_clear_project_removes_project_and_sync_but_keeps_model_key
    model = FakeModel.new
    synced_binding(model).clear_project!

    loaded = SuTakeoff::Api::ProjectBinding.load(model)
    assert_nil loaded.project_id
    assert_nil loaded.project_code
    assert_nil loaded.last_sheet_id
    assert_nil loaded.last_synced_at
    assert_equal 'model-uuid', loaded.model_key
    refute loaded.valid_project?
  end

  def test_rebinding_to_another_project_clears_previous_sync_result
    model = FakeModel.new
    binding = synced_binding(model)
    binding.update_project!(project_id: 'project-2', project_code: 'XM-002', project_name: '另一个项目')

    loaded = SuTakeoff::Api::ProjectBinding.load(model)
    assert_equal 'project-2', loaded.project_id
    assert_nil loaded.last_sheet_id
    assert_equal 'model-uuid', loaded.model_key
  end

  def test_rebinding_same_project_keeps_sync_result
    model = FakeModel.new
    binding = synced_binding(model)
    binding.update_project!(project_id: 'project-1', project_code: 'XM-001', project_name: '样板房（改名）')

    assert_equal 'sheet-1', SuTakeoff::Api::ProjectBinding.load(model).last_sheet_id
  end

  def test_legacy_binding_without_id_keeps_sync_when_id_is_filled_for_same_code
    model = FakeModel.new
    binding = synced_binding(model)
    binding.instance_variable_set(:@project_id, nil)
    binding.update_project!(project_id: 'project-1', project_code: 'XM-001', project_name: '样板房')

    loaded = SuTakeoff::Api::ProjectBinding.load(model)
    assert_equal 'project-1', loaded.project_id
    assert_equal 'sheet-1', loaded.last_sheet_id
  end

  def test_mark_synced_if_unchanged_records_when_project_still_bound
    model = FakeModel.new
    pushing = synced_binding(model)

    assert pushing.mark_synced_if_unchanged!(payload_hash: 'h2', idempotency_key: 'k2', sheet_id: 'sheet-2', model_version_id: 'v2')
    assert_equal 'sheet-2', SuTakeoff::Api::ProjectBinding.load(model).last_sheet_id
  end

  def test_mark_synced_if_unchanged_does_not_overwrite_rebinding_during_push
    model = FakeModel.new
    pushing = synced_binding(model)
    SuTakeoff::Api::ProjectBinding.load(model)
                                  .update_project!(project_id: 'project-2', project_code: 'XM-002', project_name: '新项目')

    refute pushing.mark_synced_if_unchanged!(payload_hash: 'h2', idempotency_key: 'k2', sheet_id: 'sheet-2', model_version_id: 'v2')
    loaded = SuTakeoff::Api::ProjectBinding.load(model)
    assert_equal 'project-2', loaded.project_id
    assert_nil loaded.last_sheet_id
  end

  def test_mark_synced_if_unchanged_does_not_restore_unbound_project
    model = FakeModel.new
    pushing = synced_binding(model)
    SuTakeoff::Api::ProjectBinding.load(model).clear_project!

    refute pushing.mark_synced_if_unchanged!(payload_hash: 'h2', idempotency_key: 'k2', sheet_id: 'sheet-2', model_version_id: 'v2')
    refute SuTakeoff::Api::ProjectBinding.load(model).valid_project?
  end
end
