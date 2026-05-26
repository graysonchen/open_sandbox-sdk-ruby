# frozen_string_literal: true

require_relative "execd/commands"
require_relative "execd/files"
require_relative "execd/code_interpreter"

module OpenSandbox
  class Execd
    EXECD_PORT = 44772

    attr_reader :sandbox_id

    def initialize(sandbox_id:, client: OpenSandbox.client)
      @sandbox_id = sandbox_id
      @client = client
    end

    def commands
      @commands ||= Execd::Commands.new(self)
    end

    def files
      @files ||= Execd::Files.new(self)
    end

    def code_interpreter
      @code_interpreter ||= Execd::CodeInterpreter.new(self)
    end

    # Low-level proxy helper — routes HTTP requests through the OpenSandbox server proxy
    def proxy(method:, path:, body: nil, headers: {}, raw_body: nil)
      @client.sandboxes.proxy(
        @sandbox_id,
        port: EXECD_PORT,
        method: method,
        path: path,
        body: body,
        headers: headers,
        raw_body: raw_body
      )
    end

    def proxy_stream(method:, path:, body: nil, headers: {}, raw_body: nil, &block)
      @client.sandboxes.proxy_stream(
        @sandbox_id,
        port: EXECD_PORT,
        method: method,
        path: path,
        body: body,
        headers: headers,
        raw_body: raw_body,
        &block
      )
    end

    def ping
      response = proxy(method: :get, path: "/ping")
      response.code == 200
    rescue OpenSandbox::Error
      false
    end
  end
end
