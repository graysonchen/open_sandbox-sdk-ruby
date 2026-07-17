# frozen_string_literal: true

require "shellwords"

module OpenSandbox
  # Runner: execute code or commands in an ephemeral sandbox and collect output.
  #
  # Opinionated wrapper around OpenSandbox::Client for short-lived,
  # fire-and-collect code execution. The sandbox is always cleaned up after use.
  #
  # The command is executed through the in-sandbox execd daemon (not as the
  # container entrypoint), so the returned output is the pure stdout/stderr of
  # the command — free of daemon startup banners and log timestamps — and a real
  # exit code is available. This mirrors the Python SDK's `sandbox.commands.run`.
  #
  # == Examples
  #   result = SandboxRunnerService.run_python(<<~CODE)
  #     import math
  #     print(math.sqrt(144))
  #   CODE
  #   result.output    # => "12.0\n"
  #
  #   result = OpenSandbox::Runner.python("print(2 ** 10)")
  #   result.output    # => "1024\n"
  #   result.success?  # => true
  #   result.exit_code # => 0
  #   result.elapsed   # => 3.14
  #
  #   result = OpenSandbox::Runner.node("console.log('hi')")
  #   result = OpenSandbox::Runner.shell("echo $((6 * 7))")
  #
  #   result = OpenSandbox::Runner.call(
  #     image:   "ubuntu:24.04",
  #     command: ["bash", "-c", "ls /"],
  #     timeout: 60
  #   )
  #
  class Runner
    Result = Data.define(:success, :output, :stderr, :exit_code, :sandbox_id, :elapsed) do
      alias_method :success?, :success
      def failure? = !success
    end

    DEFAULT_LIMITS  = { "cpu" => "500m", "memory" => "256Mi" }.freeze
    # Keepalive entrypoint: keeps the container Running so execd is reachable,
    # instead of running the user command as PID 1. Matches the Python SDK default.
    KEEPALIVE       = ["tail", "-f", "/dev/null"].freeze
    STARTUP_TIMEOUT = 60  # seconds to wait for sandbox to reach Running
    READY_TIMEOUT   = 30  # seconds to wait for execd to accept requests

    # ── Convenience shortcuts ─────────────────────────────────────────────

    def self.python(code, version: "3.11", timeout: nil)
      call(image: "python:#{version}-slim", command: ["python", "-c", code], timeout: timeout)
    end

    def self.node(code, version: "20", timeout: nil)
      call(image: "node:#{version}-slim", command: ["node", "-e", code], timeout: timeout)
    end

    def self.shell(command, timeout: nil)
      call(image: "ubuntu:24.04", command: ["bash", "-c", command], timeout: timeout)
    end

    def self.call(**kwargs)
      new(**kwargs).call
    end

    # ── Instance ──────────────────────────────────────────────────────────

    def initialize(
      image:,
      command:,
      env:             {},
      timeout:         nil,
      resource_limits: DEFAULT_LIMITS,
      metadata:        {}
    )
      @image           = image
      @command         = command
      @env             = env
      @timeout         = timeout || OpenSandbox.configuration.timeout
      @resource_limits = resource_limits
      @metadata        = metadata
      @client          = OpenSandbox.client
    end

    def call
      started_at = Time.now
      sandbox_id = nil

      # 1. Start the container with a keepalive entrypoint so it stays Running
      #    and execd is reachable. The user command is NOT the entrypoint.
      sandbox    = @client.sandboxes.create(
        image:           @image,
        entrypoint:      KEEPALIVE,
        env:             @env,
        timeout:         @timeout,
        resource_limits: @resource_limits,
        metadata:        @metadata
      )
      sandbox_id = sandbox.id

      # 2. Wait until the sandbox is Running (not Terminated).
      @client.sandboxes.wait_until(
        sandbox_id,
        target_state: SandboxState::RUNNING,
        timeout:      STARTUP_TIMEOUT
      ) { |s| OpenSandbox.logger.debug("[Runner] #{sandbox_id} state=#{s.status.state}") }

      # 3. Wait for execd to become responsive, then run the command through it.
      execd = Execd.new(sandbox_id: sandbox_id, client: @client)
      wait_for_execd(execd)

      command = @command.is_a?(Array) ? Shellwords.join(@command) : @command.to_s
      result  = execd.commands.run(command, timeout: @timeout)

      Result.new(
        success:    result.exit_code.to_i.zero?,
        output:     result.stdout,
        stderr:     result.stderr,
        exit_code:  result.exit_code,
        sandbox_id: sandbox_id,
        elapsed:    Time.now - started_at
      )
    rescue OpenSandbox::Error => e
      OpenSandbox.logger.error("[Runner] #{sandbox_id}: #{e.message}")
      Result.new(
        success:    false,
        output:     "Error: #{e.message}",
        stderr:     nil,
        exit_code:  nil,
        sandbox_id: sandbox_id,
        elapsed:    Time.now - started_at
      )
    ensure
      begin
        @client.sandboxes.delete(sandbox_id) if sandbox_id
      rescue OpenSandbox::Error => e
        OpenSandbox.logger.warn("[Runner] cleanup failed for #{sandbox_id}: #{e.message}")
      end
    end

    private

    # Poll execd's /ping until it responds or the timeout elapses.
    def wait_for_execd(execd, timeout: READY_TIMEOUT, interval: 0.2)
      deadline = Time.now + timeout
      until execd.ping
        raise Error, "execd not ready for sandbox #{execd.sandbox_id}" if Time.now >= deadline

        sleep interval
      end
    end
  end
end
