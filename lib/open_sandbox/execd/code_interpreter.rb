# frozen_string_literal: true

require "json"

module OpenSandbox
  class Execd
    class CodeInterpreter
      CodeResult = Data.define(:stdout, :stderr, :result, :error, :execution_count, :execution_time_ms)
      Context = Data.define(:id, :language)

      def initialize(execd)
        @execd = execd
      end

      # Create a new code execution context.
      def create_context(language: "python")
        response = @execd.proxy(method: :post, path: "/code/context", body: { language: language })
        data = JSON.parse(response.body)
        Context.new(id: data["contextId"] || data["id"], language: language)
      end

      # List active contexts.
      def list_contexts(language: nil)
        query_path = "/code/contexts"
        query_path += "?language=#{language}" if language
        response = @execd.proxy(method: :get, path: query_path)
        data = JSON.parse(response.body)
        contexts = data.is_a?(Array) ? data : (data["contexts"] || [])
        contexts.map { |c| Context.new(id: c["id"], language: c["language"]) }
      end

      # Delete a context.
      def delete_context(context_id)
        @execd.proxy(method: :delete, path: "/code/contexts/#{context_id}")
      end

      # Execute code in a context. Returns parsed result from streaming JSON/SSE response.
      # If a block is given, yields each parsed event as it arrives.
      def run(code, context_id: nil, language: "python", &block)
        context = { language: language }
        context[:id] = context_id if context_id
        body = { code: code, context: context }

        if block_given?
          parse_streaming_response(block) do |chunk_handler|
            @execd.proxy_stream(method: :post, path: "/code", body: body, &chunk_handler)
          end
        else
          response = @execd.proxy(method: :post, path: "/code", body: body)
          parse_sse_code_response(response.body)
        end
      end

      private

      def parse_streaming_response(event_callback)
        buffer = +""
        events = []

        handler = lambda do |chunk|
          buffer << chunk
          while (newline_index = buffer.index("\n"))
            line = buffer.slice!(0..newline_index).strip
            next if line.empty?

            event = parse_event_line(line)
            next unless event

            events << event
            event_callback.call(event)
          end
        end

        yield handler
        unless buffer.strip.empty?
          event = parse_event_line(buffer.strip)
          if event
            events << event
            event_callback.call(event)
          end
        end
        build_result_from_events(events)
      end

      private

      def parse_sse_code_response(body)
        events = body.to_s.each_line.filter_map { |line| parse_event_line(line.strip) }
        build_result_from_events(events)
      end

      def parse_event_line(line)
        return nil if line.empty?

        json_str = line.start_with?("data:") ? line.sub(/\Adata:\s*/, "") : line
        return nil if json_str.empty?

        JSON.parse(json_str)
      rescue JSON::ParserError
        nil
      end

      def build_result_from_events(events)
        stdout_lines = []
        stderr_lines = []
        result_text = nil
        error_text = nil
        exec_count = nil
        exec_time = nil

        events.each do |data|
          case data["type"]
          when "stdout"
            stdout_lines << data["text"]
          when "stderr"
            stderr_lines << data["text"]
          when "result"
            result_text = data["text"]
          when "error"
            error = data["error"]
            error_text = data["text"] || data["message"] || error&.dig("evalue") || error&.dig("ename")
          when "execution_complete"
            exec_time = data["executionTimeInMillis"] || data["execution_time"]
          when "execution_count"
            exec_count = data["count"]
          end
        end

        CodeResult.new(
          stdout: stdout_lines.join,
          stderr: stderr_lines.join,
          result: result_text,
          error: error_text,
          execution_count: exec_count,
          execution_time_ms: exec_time
        )
      end
    end
  end
end
