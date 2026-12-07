require_relative 'test_helper'

class TestAuthSession < Minitest::Test
  class FakeClient
    attr_reader :calls

    def initialize(login_response: nil, refresh_response: nil, me_response: nil, logout_error: nil)
      @login_response = login_response
      @refresh_response = refresh_response
      @me_response = me_response
      @logout_error = logout_error
      @calls = []
    end

    def login(username:, password:, tenant_id: nil)
      @calls << [:login, username, password, tenant_id]
      raise @login_response if @login_response.is_a?(Exception)

      @login_response
    end

    def refresh(refresh_token:)
      @calls << [:refresh, refresh_token]
      raise @refresh_response if @refresh_response.is_a?(Exception)

      @refresh_response
    end

    def me(access_token:)
      @calls << [:me, access_token]
      @me_response
    end

    def logout(access_token:)
      @calls << [:logout, access_token]
      raise @logout_error if @logout_error

      nil
    end
  end

  def auth_response(access: 'access-1', refresh: 'refresh-1', permissions: ['quantity:ingest'])
    {
      'access_token' => access,
      'refresh_token' => refresh,
      'expires_in' => 3600,
      'subject' => {
        'client_id' => 'su-plugin',
        'permissions' => permissions,
        'tenant_id' => 'tenant-1'
      }
    }
  end

  def test_login_validates_identity_and_stores_refresh_token
    store = SuTakeoff::Api::MemoryCredentialStore.new
    client = FakeClient.new(
      login_response: auth_response,
      me_response: {
        'client_id' => 'su-plugin',
        'permissions' => ['quantity:ingest'],
        'tenant_id' => 'tenant-1'
      }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    state = session.login(username: ' user@example.com ', password: 'secret')

    assert_equal(:signed_in, state[:status])
    assert state[:can_push]
    assert_equal('refresh-1', store.read('user@example.com'))
    assert_equal([:login, 'user@example.com', 'secret', nil], client.calls.first)
    assert_equal([:me, 'access-1'], client.calls.last)
  end

  def test_login_keeps_identity_when_permission_is_missing
    store = SuTakeoff::Api::MemoryCredentialStore.new
    client = FakeClient.new(
      login_response: auth_response(permissions: []),
      me_response: {
        'client_id' => 'su-plugin',
        'permissions' => []
      }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    state = session.login(username: 'user@example.com', password: 'secret')

    assert_equal(:signed_in, state[:status])
    refute state[:can_push]
    assert_equal('PERMISSION_DENIED', session.last_error.code)
  end

  def test_failed_identity_validation_does_not_persist_refresh_token
    store = SuTakeoff::Api::MemoryCredentialStore.new
    client = FakeClient.new(
      login_response: auth_response,
      me_response: { 'client_id' => 'another-client', 'permissions' => ['quantity:ingest'] }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    assert_raises(SuTakeoff::Api::ApiError) do
      session.login(username: 'user@example.com', password: 'secret')
    end
    assert_nil store.read('user@example.com')
  end

  def test_tenant_selection_required_sets_state_without_raising
    error = SuTakeoff::Api::ApiError.new(
      '请选择租户',
      status: 400,
      code: 'TENANT_SELECTION_REQUIRED',
      body: {
        'detail' => {
          'code' => 'TENANT_SELECTION_REQUIRED',
          'message' => 'Please select a tenant',
          'available_tenants' => [
            { 'tenant_id' => 't1', 'tenant_name' => '租户 1' }
          ]
        }
      }
    )
    client = FakeClient.new(login_response: error)
    session = SuTakeoff::Api::AuthSession.new(
      api_client: client,
      credential_store: SuTakeoff::Api::MemoryCredentialStore.new
    )

    state = session.login(username: 'user@example.com', password: 'secret')

    assert_equal(:tenant_selection_required, state[:status])
    assert_equal([{ 'tenant_id' => 't1', 'tenant_name' => '租户 1' }], state[:available_tenants])
  end

  def test_refresh_rotates_token_and_updates_store
    store = SuTakeoff::Api::MemoryCredentialStore.new
    store.write('user@example.com', 'old-refresh')
    client = FakeClient.new(
      refresh_response: auth_response(access: 'access-2', refresh: 'refresh-2'),
      me_response: {
        'client_id' => 'su-plugin',
        'permissions' => ['quantity:ingest']
      }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    state = session.restore(username: 'user@example.com')

    assert_equal(:signed_in, state[:status])
    assert_equal('refresh-2', store.read('user@example.com'))
    assert_equal([:refresh, 'old-refresh'], client.calls.first)
  end

  def test_with_access_token_retry_refreshes_once_on_401
    store = SuTakeoff::Api::MemoryCredentialStore.new
    client = FakeClient.new(
      login_response: auth_response(access: 'access-1', refresh: 'refresh-1'),
      refresh_response: auth_response(access: 'access-2', refresh: 'refresh-2'),
      me_response: {
        'client_id' => 'su-plugin',
        'permissions' => ['quantity:ingest']
      }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)
    session.login(username: 'user@example.com', password: 'secret')
    attempts = []

    result = session.with_access_token_retry do |token|
      attempts << token
      raise SuTakeoff::Api::ApiError.new('unauthorized', status: 401, code: 'AUTH_INVALID') if attempts.length == 1

      'ok'
    end

    assert_equal('ok', result)
    assert_equal(['access-1', 'access-2'], attempts)
  end

  def test_logout_clears_tokens_even_when_remote_logout_fails
    store = SuTakeoff::Api::MemoryCredentialStore.new
    client = FakeClient.new(
      login_response: auth_response,
      me_response: {
        'client_id' => 'su-plugin',
        'permissions' => ['quantity:ingest']
      },
      logout_error: SuTakeoff::Api::ApiError.new('server down', status: 500, code: 'HTTP_500')
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)
    session.login(username: 'user@example.com', password: 'secret')

    state = session.logout

    assert_equal(:signed_out, state[:status])
    assert_nil store.read('user@example.com')
  end

  def test_restore_skips_me_when_refresh_subject_has_identity_and_records_timings
    store = SuTakeoff::Api::MemoryCredentialStore.new
    store.write('user@example.com', 'old-refresh')
    refresh_payload = auth_response(access: 'access-2', refresh: 'refresh-2')
    client = FakeClient.new(
      refresh_response: refresh_payload,
      me_response: { 'client_id' => 'su-plugin', 'permissions' => ['quantity:ingest'] }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    state = session.restore(username: 'user@example.com')

    assert_equal(:signed_in, state[:status])
    assert state[:can_push]
    assert_equal([[:refresh, 'old-refresh']], client.calls)
    assert_equal(refresh_payload['subject'], session.identity)

    timings = session.last_restore_timings
    assert_equal(true, timings[:me_skipped])
    assert_nil timings[:me_api_ms]
    assert_kind_of(Numeric, timings[:credential_read_ms])
    assert_kind_of(Numeric, timings[:refresh_api_ms])
    assert_kind_of(Numeric, timings[:credential_write_ms])
    assert_kind_of(Numeric, timings[:total_ms])
    assert_operator timings[:credential_read_ms], :>=, 0
    assert_operator timings[:refresh_api_ms], :>=, 0
    assert_operator timings[:credential_write_ms], :>=, 0
    assert_operator timings[:total_ms], :>=, 0
  end

  def test_restore_skips_me_when_refresh_subject_has_empty_permissions_array
    store = SuTakeoff::Api::MemoryCredentialStore.new
    store.write('user@example.com', 'old-refresh')
    client = FakeClient.new(
      refresh_response: auth_response(access: 'access-2', refresh: 'refresh-2', permissions: []),
      me_response: { 'client_id' => 'su-plugin', 'permissions' => ['quantity:ingest'] }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    state = session.restore(username: 'user@example.com')

    assert_equal(:signed_in, state[:status])
    refute state[:can_push]
    assert_equal('PERMISSION_DENIED', session.last_error.code)
    assert_equal([[:refresh, 'old-refresh']], client.calls)
    assert_equal(true, session.last_restore_timings[:me_skipped])
  end

  def test_restore_rejects_wrong_client_id_from_refresh_subject_without_calling_me
    store = SuTakeoff::Api::MemoryCredentialStore.new
    store.write('user@example.com', 'old-refresh')
    bad_refresh = auth_response(access: 'access-2', refresh: 'refresh-2')
    bad_refresh['subject']['client_id'] = 'another-client'
    client = FakeClient.new(
      refresh_response: bad_refresh,
      me_response: { 'client_id' => 'su-plugin', 'permissions' => ['quantity:ingest'] }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    err = assert_raises(SuTakeoff::Api::ApiError) do
      session.restore(username: 'user@example.com')
    end
    assert_equal('WRONG_CLIENT', err.code)
    assert_equal(403, err.status)
    assert_equal(:expired, session.status)
    assert_nil store.read('user@example.com')
    assert_equal([[:refresh, 'old-refresh']], client.calls)
  end

  def test_restore_falls_back_to_me_when_refresh_subject_is_incomplete
    store = SuTakeoff::Api::MemoryCredentialStore.new
    store.write('user@example.com', 'old-refresh')
    incomplete_refresh = {
      'access_token' => 'access-2',
      'refresh_token' => 'refresh-2',
      'expires_in' => 3600,
      'subject' => { 'client_id' => 'su-plugin', 'permissions' => nil }
    }
    client = FakeClient.new(
      refresh_response: incomplete_refresh,
      me_response: { 'client_id' => 'su-plugin', 'permissions' => ['quantity:ingest'], 'tenant_id' => 'tenant-1' }
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    state = session.restore(username: 'user@example.com')

    assert_equal(:signed_in, state[:status])
    assert state[:can_push]
    assert_equal([[:refresh, 'old-refresh'], [:me, 'access-2']], client.calls)
    assert_equal(false, session.last_restore_timings[:me_skipped])
    assert_kind_of(Numeric, session.last_restore_timings[:me_api_ms])
    assert_operator session.last_restore_timings[:me_api_ms], :>=, 0
  end

  def test_restore_without_stored_token_records_read_timing_and_skips_api
    store = SuTakeoff::Api::MemoryCredentialStore.new
    client = FakeClient.new(refresh_response: auth_response)
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    state = session.restore(username: 'user@example.com')

    assert_equal(:signed_out, state[:status])
    assert_empty client.calls
    timings = session.last_restore_timings
    assert_kind_of(Numeric, timings[:credential_read_ms])
    assert_kind_of(Numeric, timings[:total_ms])
    assert_nil timings[:refresh_api_ms]
    assert_nil timings[:me_api_ms]
    assert_nil timings[:credential_write_ms]
  end

  def test_restore_records_timings_and_clears_tokens_when_refresh_fails
    store = SuTakeoff::Api::MemoryCredentialStore.new
    store.write('user@example.com', 'old-refresh')
    client = FakeClient.new(
      refresh_response: SuTakeoff::Api::ApiError.new('expired', status: 401, code: 'REFRESH_EXPIRED')
    )
    session = SuTakeoff::Api::AuthSession.new(api_client: client, credential_store: store)

    err = assert_raises(SuTakeoff::Api::ApiError) do
      session.restore(username: 'user@example.com')
    end
    assert_equal('REFRESH_EXPIRED', err.code)
    assert_nil store.read('user@example.com')

    timings = session.last_restore_timings
    assert_kind_of(Numeric, timings[:credential_read_ms])
    assert_kind_of(Numeric, timings[:refresh_api_ms])
    assert_kind_of(Numeric, timings[:total_ms])
    assert_nil timings[:me_api_ms]
    assert_nil timings[:credential_write_ms]
  end
end
