require_relative 'test_helper'
require 'fiddle'

class TestWindowsCredentialStore < Minitest::Test
  # 模拟 Windows 凭据管理器：按 TargetName 保存二进制 blob。
  class FakeNative
    attr_reader :entries, :writes

    def initialize(available: true)
      @available = available
      @entries = {}
      @writes = []
    end

    def available?
      @available
    end

    def write(target, user, blob)
      @writes << [target, user, blob]
      @entries[target] = blob.dup
      true
    end

    def read(target)
      @entries[target]
    end

    def delete(target)
      !@entries.delete(target).nil?
    end
  end

  def store(native = FakeNative.new, namespace: 'su_takeoff_api:production:gzzyai.com')
    SuTakeoff::Api::WindowsCredentialStore.new(namespace: namespace, native: native)
  end

  def test_roundtrip_keeps_utf8_secret_under_namespaced_target
    native = FakeNative.new
    credential_store = store(native)

    assert credential_store.write('设计师@example.com', 'refresh-令牌-123')
    target, user, blob = native.writes.first
    assert_equal 'su_takeoff_api:production:gzzyai.com:设计师@example.com', target
    assert_equal '设计师@example.com', user
    assert_equal Encoding::BINARY, blob.encoding

    value = credential_store.read('设计师@example.com')
    assert_equal 'refresh-令牌-123', value
    assert_equal Encoding::UTF_8, value.encoding
  end

  def test_environments_do_not_share_tokens
    native = FakeNative.new
    store(native, namespace: 'su_takeoff_api:production:gzzyai.com').write('a@example.com', 'prod')
    store(native, namespace: 'su_takeoff_api:development:127.0.0.1').write('a@example.com', 'dev')

    assert_equal 'prod', store(native, namespace: 'su_takeoff_api:production:gzzyai.com').read('a@example.com')
    assert_equal 'dev', store(native, namespace: 'su_takeoff_api:development:127.0.0.1').read('a@example.com')
  end

  def test_missing_credential_reads_nil_and_delete_is_idempotent
    credential_store = store

    assert_nil credential_store.read('nobody@example.com')
    assert credential_store.delete('nobody@example.com')
  end

  def test_delete_removes_saved_token
    credential_store = store
    credential_store.write('a@example.com', 'token')

    assert credential_store.delete('a@example.com')
    assert_nil credential_store.read('a@example.com')
  end

  def test_rejects_empty_or_oversized_secret
    credential_store = store

    refute credential_store.write('a@example.com', '')
    refute credential_store.write('a@example.com', 'x' * (SuTakeoff::Api::WindowsCredentialStore::MAX_BLOB_BYTES + 1))
    assert credential_store.write('a@example.com', 'x' * SuTakeoff::Api::WindowsCredentialStore::MAX_BLOB_BYTES)
  end

  def test_unavailable_native_degrades_to_in_process_session
    credential_store = store(FakeNative.new(available: false))

    refute credential_store.available?
    refute credential_store.write('a@example.com', 'token')
    assert_nil credential_store.read('a@example.com')
    assert credential_store.delete('a@example.com')
  end

  def test_native_errors_never_break_login_flow
    failing = FakeNative.new
    %i[write read delete].each do |name|
      failing.define_singleton_method(name) { |*| raise Fiddle::DLError, 'boom' }
    end
    credential_store = store(failing)

    refute credential_store.write('a@example.com', 'token')
    assert_nil credential_store.read('a@example.com')
    assert credential_store.delete('a@example.com')
  end

  def test_session_persists_through_auth_session_restore
    native = FakeNative.new
    credential_store = store(native)
    credential_store.write('a@example.com', 'saved-refresh')

    reopened = store(native)
    assert reopened.available?
    assert_equal 'saved-refresh', reopened.read('a@example.com')
  end

  # ---- CREDENTIALW 结构体（x64 布局）----

  def test_credential_struct_layout_matches_x64_credentialw
    bytes = SuTakeoff::Api::WinCredNative.pack_credential(
      target_addr: 0x1111_2222_3333_4444, user_addr: 0x5555_6666_7777_8888,
      blob_addr: 0x0000_0000_9999_AAAA, blob_size: 123
    )

    assert_equal 80, bytes.bytesize
    assert_equal 0, bytes.byteslice(0, 4).unpack1('L<')                          # Flags
    assert_equal 1, bytes.byteslice(4, 4).unpack1('L<')                          # Type = GENERIC
    assert_equal 0x1111_2222_3333_4444, bytes.byteslice(8, 8).unpack1('Q<')      # TargetName
    assert_equal 0, bytes.byteslice(16, 8).unpack1('Q<')                         # Comment
    assert_equal 123, bytes.byteslice(32, 4).unpack1('L<')                       # CredentialBlobSize
    assert_equal 0x0000_0000_9999_AAAA, bytes.byteslice(40, 8).unpack1('Q<')     # CredentialBlob
    assert_equal 2, bytes.byteslice(48, 4).unpack1('L<')                         # Persist = LOCAL_MACHINE
    assert_equal 0, bytes.byteslice(52, 4).unpack1('L<')                         # AttributeCount
    assert_equal 0x5555_6666_7777_8888, bytes.byteslice(72, 8).unpack1('Q<')     # UserName
  end

  def test_blob_location_reads_back_packed_fields
    bytes = SuTakeoff::Api::WinCredNative.pack_credential(
      target_addr: 1, user_addr: 2, blob_addr: 0xDEAD_BEEF, blob_size: 42
    )

    assert_equal [42, 0xDEAD_BEEF], SuTakeoff::Api::WinCredNative.blob_location(bytes)
  end

  def test_blob_pointer_roundtrip_in_process_memory
    secret = 'refresh-令牌'.b
    bytes = SuTakeoff::Api::WinCredNative.pack_credential(
      target_addr: 1, user_addr: 2, blob_addr: Fiddle::Pointer[secret].to_i, blob_size: secret.bytesize
    )
    size, addr = SuTakeoff::Api::WinCredNative.blob_location(bytes)

    assert_equal secret, Fiddle::Pointer.new(addr)[0, size]
  end

  def test_wide_string_is_null_terminated_utf16le
    wide = SuTakeoff::Api::WinCredNative.wide('ab令')

    assert_equal "a\0b\0".b + '令'.encode('UTF-16LE').b + "\0\0".b, wide
    assert_equal Encoding::BINARY, wide.encoding
  end

  def test_native_reports_unavailable_off_windows
    skip 'Windows 上由真实凭据管理器验证' if RbConfig::CONFIG['host_os'] =~ /mswin|mingw|cygwin/

    refute SuTakeoff::Api::WinCredNative.new.available?
  end
end
