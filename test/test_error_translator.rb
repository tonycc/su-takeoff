# frozen_string_literal: true

require_relative 'test_helper'
require_relative '../src/api/api_error'
require_relative '../src/api/error_translator'

class TestErrorTranslator < Minitest::Test
  def test_auth_error_code_is_translated
    error = SuTakeoff::Api::ApiError.new('unauthorized', status: 401, code: 'AUTH_INVALID')

    assert_equal('账号或密码错误，请重新输入', SuTakeoff::Api::ErrorTranslator.login_message(error))
  end

  def test_network_timeout_message_is_translated
    assert_equal(
      '请求超时，请检查网络连接后重试',
      SuTakeoff::Api::ErrorTranslator.login_message('Net::ReadTimeout with #<TCPSocket>')
    )
  end

  def test_invalid_credentials_message_is_translated
    assert_equal(
      '账号或密码错误，请重新输入',
      SuTakeoff::Api::ErrorTranslator.login_message('Invalid credentials')
    )
  end

  def test_prefixed_invalid_credentials_message_is_translated
    assert_equal(
      '账号或密码错误，请重新输入',
      SuTakeoff::Api::ErrorTranslator.login_message('登录状态校验失败：Invalid credentials')
    )
  end

  def test_socket_error_message_is_translated
    assert_equal(
      '无法解析 API 域名，请检查网络或 API 地址',
      SuTakeoff::Api::ErrorTranslator.login_message('SocketError: getaddrinfo: nodename nor servname provided')
    )
  end

  def test_validation_error_code_is_translated
    error = SuTakeoff::Api::ApiError.new(
      'String should have at least 1 character',
      status: 422,
      code: 'VALIDATION_ERROR'
    )

    assert_equal('账号或密码格式不正确，请检查后重试', SuTakeoff::Api::ErrorTranslator.login_message(error))
  end

  def test_existing_chinese_message_is_preserved
    assert_equal('请输入密码', SuTakeoff::Api::ErrorTranslator.login_message('请输入密码'))
  end

  def test_query_scope_denied_is_not_reported_as_plugin_access_denied
    error = SuTakeoff::Api::ApiError.new('forbidden', status: 403, code: 'PROJECT_SCOPE_DENIED')

    assert_equal(
      '当前账号无权访问该项目，请确认项目所属公司或关联的设计供应商',
      SuTakeoff::Api::ErrorTranslator.query_message(error)
    )
  end

  def test_query_catalog_scope_denied_is_translated
    error = SuTakeoff::Api::ApiError.new('forbidden', status: 403, code: 'CATALOG_SCOPE_DENIED')

    assert_equal('供应商账号未绑定可用供应商，无法查询物料', SuTakeoff::Api::ErrorTranslator.query_message(error))
  end

  def test_query_unknown_403_prefers_chinese_server_message
    error = SuTakeoff::Api::ApiError.new('无权查看该项目', status: 403, code: 'SOMETHING_NEW')

    assert_equal('无权查看该项目', SuTakeoff::Api::ErrorTranslator.query_message(error))
  end

  def test_query_network_error_reuses_generic_translation
    assert_equal(
      '请求超时，请检查网络连接后重试',
      SuTakeoff::Api::ErrorTranslator.query_message('Net::ReadTimeout')
    )
  end

  def test_query_expired_session_is_not_reported_as_wrong_password
    error = SuTakeoff::Api::ApiError.new('Invalid refresh token', status: 401, code: 'AUTH_INVALID')

    assert_equal('登录已过期，请重新登录', SuTakeoff::Api::ErrorTranslator.query_message(error))
  end

  def test_query_validation_and_rate_limit_do_not_use_login_wording
    validation = SuTakeoff::Api::ApiError.new('field required', status: 422, code: 'VALIDATION_ERROR')
    bad_request = SuTakeoff::Api::ApiError.new('bad request', status: 400, code: 'HTTP_400')
    limited = SuTakeoff::Api::ApiError.new('too many', status: 429, code: 'RATE_LIMITED')

    assert_equal('查询参数不符合接口要求，请调整关键字后重试', SuTakeoff::Api::ErrorTranslator.query_message(validation))
    assert_equal('查询参数不正确，请调整关键字后重试', SuTakeoff::Api::ErrorTranslator.query_message(bad_request))
    assert_equal('查询过于频繁，请稍后重试', SuTakeoff::Api::ErrorTranslator.query_message(limited))
  end
end
