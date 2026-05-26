# frozen_string_literal: true

module OpenSandbox
  class Execd
    class Commands
      CommandResult = Data.define(:stdout, :stderr, :exit_code, :execution_time_ms)

      def initialize(execd)
        @execd = execd
      end

      # Run a shell command and wait for completion.
      # The execd API returns SSE-formatted response.
      def run(command, timeout: 60)
        response = @execd.proxy(
          method: :post,
          path: "/command",
          body: { command: command, timeout: timeout, background: false }
        )
        parse_sse_response(response.body)
      end

      private

      def parse_sse_response(body)
        stdout_lines = []
        stderr_lines = []
        exit_code = nil
        exec_time = nil

        body.to_s.each_line do |line|
          line = line.strip
          next if line.empty?
          json_str = line.start_with?("data:") ? line.sub(/\Adata:\s*/, "") : line
          next if json_str.empty?

          data = JSON.parse(json_str)
          case data["type"]
          when "stdout"
            stdout_lines << data["text"]
          when "stderr"
            stderr_lines << data["text"]
          when "execution_complete"
            exit_code = data["exitCode"] || data["exit_code"] || 0
            exec_time = data["executionTimeInMillis"] || data["execution_time"]
          end
        rescue JSON::ParserError
          next
        end

        CommandResult.new(
          stdout: stdout_lines.join,
          stderr: stderr_lines.join,
          exit_code: exit_code || 0,
          execution_time_ms: exec_time
        )
      end
    end
  end
end
