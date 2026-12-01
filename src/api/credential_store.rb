# src/api/credential_store.rb
require 'rbconfig'
require 'open3'
require 'timeout'

module SuTakeoff
  module Api
    class CredentialStore
      class Unavailable < StandardError; end

      DEFAULT_NAMESPACE = 'su_takeoff_api'.freeze

      def self.default(namespace: DEFAULT_NAMESPACE)
        host_os = RbConfig::CONFIG['host_os'].downcase
        if host_os.include?('darwin')
          MacOSKeychainStore.new(namespace: namespace)
        elsif host_os =~ /mswin|mingw|cygwin/
          store = WindowsCredentialStore.new(namespace: namespace)
          # 系统接口加载失败（极少见）时降级为进程内会话，不阻塞登录。
          store.available? ? store : UnavailableStore.new(namespace: namespace)
        else
          UnavailableStore.new(namespace: namespace)
        end
      end

      def initialize(namespace: DEFAULT_NAMESPACE)
        @namespace = namespace
      end

      def read(_account)
        raise NotImplementedError
      end

      def write(_account, _secret)
        raise NotImplementedError
      end

      def delete(_account)
        raise NotImplementedError
      end

      def available?
        true
      end

      private

      def service_name(account)
        "#{@namespace}:#{account}"
      end
    end

    class UnavailableStore < CredentialStore
      def read(_account)
        nil
      end

      def write(_account, _secret)
        false
      end

      def delete(_account)
        true
      end

      def available?
        false
      end
    end

    class MemoryCredentialStore < CredentialStore
      def initialize(namespace: DEFAULT_NAMESPACE)
        super
        @secrets = {}
      end

      def read(account)
        @secrets[service_name(account)]
      end

      def write(account, secret)
        @secrets[service_name(account)] = secret
        true
      end

      def delete(account)
        @secrets.delete(service_name(account))
        true
      end
    end

    class MacOSKeychainStore < CredentialStore
      SECURITY_TIMEOUT_SECONDS = 5 unless const_defined?(:SECURITY_TIMEOUT_SECONDS)

      def read(account)
        stdout, _stderr, status = capture_security(
          'security', 'find-generic-password',
          '-a', account.to_s,
          '-s', service_name(account),
          '-w'
        )
        return nil unless status.success?

        stdout.to_s.chomp
      end

      def write(account, secret)
        _stdout, _stderr, status = capture_security(
          'security', 'add-generic-password',
          '-U',
          '-a', account.to_s,
          '-s', service_name(account),
          '-w', secret.to_s
        )
        status.success?
      end

      def delete(account)
        _stdout, _stderr, _status = capture_security(
          'security', 'delete-generic-password',
          '-a', account.to_s,
          '-s', service_name(account)
        )
        true
      end

      private

      def capture_security(*cmd)
        Timeout.timeout(SECURITY_TIMEOUT_SECONDS) { Open3.capture3(*cmd) }
      rescue Timeout::Error
        ['', 'security command timeout', failed_status]
      end

      def failed_status
        Struct.new(:success?).new(false)
      end
    end

    # Windows 凭据管理器（Credential Manager）中的「普通凭据」。
    # 以 TargetName = "<namespace>:<account>" 保存 refresh token，按当前 Windows 用户隔离，
    # 持久化到本机（CRED_PERSIST_LOCAL_MACHINE），重启 SketchUp / 系统后仍可恢复会话。
    # 系统调用封装在 WinCredNative 中，测试可注入假实现。
    class WindowsCredentialStore < CredentialStore
      # CRED_MAX_CREDENTIAL_BLOB_SIZE = 5 * 512 字节
      MAX_BLOB_BYTES = 2560 unless const_defined?(:MAX_BLOB_BYTES)

      def initialize(namespace: DEFAULT_NAMESPACE, native: nil)
        super(namespace: namespace)
        @native = native
      end

      def available?
        native&.available? || false
      end

      def read(account)
        return nil unless available?

        bytes = native.read(service_name(account))
        return nil if bytes.nil? || bytes.empty?

        bytes.dup.force_encoding(Encoding::UTF_8)
      rescue StandardError
        nil
      end

      def write(account, secret)
        return false unless available?

        blob = secret.to_s.dup.force_encoding(Encoding::BINARY)
        return false if blob.empty? || blob.bytesize > MAX_BLOB_BYTES

        native.write(service_name(account), account.to_s, blob)
      rescue StandardError
        false
      end

      def delete(account)
        return true unless available?

        native.delete(service_name(account))
        true
      rescue StandardError
        true
      end

      private

      def native
        @native ||= WinCredNative.new
      end
    end

    # advapi32.dll 中 CredWriteW / CredReadW / CredDeleteW / CredFree 的 Fiddle 绑定。
    # 仅支持 64 位进程（SketchUp 2017 起只有 64 位）。CREDENTIALW 结构按 x64 布局手工打包：
    #   0 Flags, 4 Type, 8 TargetName, 16 Comment, 24 LastWritten(FILETIME),
    #   32 CredentialBlobSize, 40 CredentialBlob, 48 Persist, 52 AttributeCount,
    #   56 Attributes, 64 TargetAlias, 72 UserName；共 80 字节。
    class WinCredNative
      CRED_TYPE_GENERIC = 1 unless const_defined?(:CRED_TYPE_GENERIC)
      CRED_PERSIST_LOCAL_MACHINE = 2 unless const_defined?(:CRED_PERSIST_LOCAL_MACHINE)
      CREDENTIAL_SIZE = 80 unless const_defined?(:CREDENTIAL_SIZE)
      BLOB_SIZE_OFFSET = 32 unless const_defined?(:BLOB_SIZE_OFFSET)
      BLOB_OFFSET = 40 unless const_defined?(:BLOB_OFFSET)

      def self.pack_credential(target_addr:, user_addr:, blob_addr:, blob_size:)
        [
          0, CRED_TYPE_GENERIC, # Flags, Type
          target_addr, 0,       # TargetName, Comment
          0, 0,                 # LastWritten（写入时忽略）
          blob_size, 0,         # CredentialBlobSize + 对齐填充
          blob_addr,            # CredentialBlob
          CRED_PERSIST_LOCAL_MACHINE, 0, # Persist, AttributeCount
          0, 0,                 # Attributes, TargetAlias
          user_addr             # UserName
        ].pack('L<L<Q<Q<L<L<L<L<Q<L<L<Q<Q<Q<')
      end

      # 从 CredReadW 返回的 CREDENTIALW 前 48 字节中取出 blob 的长度与地址。
      def self.blob_location(struct_bytes)
        [struct_bytes.byteslice(BLOB_SIZE_OFFSET, 4).unpack1('L<'),
         struct_bytes.byteslice(BLOB_OFFSET, 8).unpack1('Q<')]
      end

      def self.wide(text)
        text.to_s.encode(Encoding::UTF_16LE).force_encoding(Encoding::BINARY) + "\0\0".b
      end

      def initialize
        @available = load_functions
      end

      def available?
        @available
      end

      def write(target, user, blob)
        target_w = self.class.wide(target)
        user_w = self.class.wide(user)
        blob_buf = blob.b
        credential = self.class.pack_credential(
          target_addr: Fiddle::Pointer[target_w].to_i,
          user_addr: Fiddle::Pointer[user_w].to_i,
          blob_addr: Fiddle::Pointer[blob_buf].to_i,
          blob_size: blob_buf.bytesize
        )
        # 局部变量保持字符串存活，调用期间指针有效。
        @cred_write.call(Fiddle::Pointer[credential], 0) != 0
      end

      def read(target)
        target_w = self.class.wide(target)
        out = Fiddle::Pointer.malloc(Fiddle::SIZEOF_VOIDP, Fiddle::RUBY_FREE)
        ok = @cred_read.call(Fiddle::Pointer[target_w], CRED_TYPE_GENERIC, 0, out) != 0
        return nil unless ok # ERROR_NOT_FOUND 等一律视为没有已保存的会话

        credential_addr = out[0, Fiddle::SIZEOF_VOIDP].unpack1('Q<')
        return nil if credential_addr.zero?

        begin
          size, blob_addr = self.class.blob_location(Fiddle::Pointer.new(credential_addr)[0, BLOB_OFFSET + 8])
          return nil if size.zero? || blob_addr.zero?

          Fiddle::Pointer.new(blob_addr)[0, size]
        ensure
          @cred_free.call(credential_addr)
        end
      end

      def delete(target)
        @cred_delete.call(Fiddle::Pointer[self.class.wide(target)], CRED_TYPE_GENERIC, 0) != 0
      end

      private

      def load_functions
        return false unless RbConfig::CONFIG['host_os'] =~ /mswin|mingw|cygwin/

        require 'fiddle'
        return false unless Fiddle::SIZEOF_VOIDP == 8

        advapi = Fiddle.dlopen('advapi32.dll')
        voidp = Fiddle::TYPE_VOIDP
        int = Fiddle::TYPE_INT
        @cred_write = Fiddle::Function.new(advapi['CredWriteW'], [voidp, int], int)
        @cred_read = Fiddle::Function.new(advapi['CredReadW'], [voidp, int, int, voidp], int)
        @cred_delete = Fiddle::Function.new(advapi['CredDeleteW'], [voidp, int, int], int)
        @cred_free = Fiddle::Function.new(advapi['CredFree'], [voidp], Fiddle::TYPE_VOID)
        true
      rescue LoadError, StandardError
        false
      end
    end
  end
end
