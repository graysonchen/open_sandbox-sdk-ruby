# frozen_string_literal: true

require_relative "test_helper"

class ExecdTest < Minitest::Test
  def setup
    @sandbox_id = "sbx-test-123"
    @execd = OpenSandbox::Execd.new(sandbox_id: @sandbox_id)
  end

  # === Commands ===

  def test_commands_run_parses_sse_response
    sse_body = <<~SSE
      data: {"type":"stdout","text":"hello\\n"}
      data: {"type":"execution_complete","exitCode":0,"executionTimeInMillis":150}
    SSE

    mock_response = Minitest::Mock.new
    mock_response.expect(:body, sse_body)
    mock_response.expect(:code, 200)

    @execd.stub(:proxy, mock_response) do
      result = @execd.commands.run("echo hello")
      assert_equal "hello\n", result.stdout
      assert_equal "", result.stderr
      assert_equal 0, result.exit_code
      assert_equal 150, result.execution_time_ms
    end
  end

  def test_commands_run_captures_stderr
    sse_body = <<~SSE
      data: {"type":"stderr","text":"warning: something\\n"}
      data: {"type":"stdout","text":"output\\n"}
      data: {"type":"execution_complete","exitCode":1,"executionTimeInMillis":50}
    SSE

    mock_response = Minitest::Mock.new
    mock_response.expect(:body, sse_body)
    mock_response.expect(:code, 200)

    @execd.stub(:proxy, mock_response) do
      result = @execd.commands.run("bad command")
      assert_equal "output\n", result.stdout
      assert_equal "warning: something\n", result.stderr
      assert_equal 1, result.exit_code
    end
  end

  # === Files ===

  def test_files_write_files_sends_correct_body
    mock_response = Minitest::Mock.new
    mock_response.expect(:code, 201)
    mock_response.expect(:code, 201)

    called_with = nil
    proxy_stub = lambda { |method:, path:, body: nil, headers: {}, raw_body: nil|
      called_with = { method: method, path: path, body: body, headers: headers, raw_body: raw_body }
      mock_response
    }

    @execd.stub(:proxy, proxy_stub) do
      entry = OpenSandbox::Execd::Files::WriteEntry.new(
        path: "/workspace/test.txt", data: "hello", mode: 644
      )
      result = @execd.files.write_files([entry])
      assert result
      assert_equal :post, called_with[:method]
      assert_equal "/files/upload", called_with[:path]
      assert_includes called_with[:headers]["Content-Type"], "multipart/form-data"
      assert_includes called_with[:raw_body], "hello"
      assert_includes called_with[:raw_body], "/workspace/test.txt"
    end
  end

  def test_files_write_files_sends_multipart_raw_body
    mock_response = Minitest::Mock.new
    mock_response.expect(:code, 201)
    mock_response.expect(:code, 201)

    called_with = nil
    proxy_stub = lambda { |method:, path:, body: nil, headers: {}, raw_body: nil|
      called_with = { body: body, headers: headers, raw_body: raw_body }
      mock_response
    }

    @execd.stub(:proxy, proxy_stub) do
      binary_data = "\x00\x01\x02".b
      entry = OpenSandbox::Execd::Files::WriteEntry.new(
        path: "/workspace/bin.dat", data: binary_data, mode: 644
      )
      @execd.files.write_files([entry])
      assert_nil called_with[:body]
      assert_includes called_with[:headers]["Content-Type"], "multipart/form-data"
      assert_includes called_with[:raw_body], "/workspace/bin.dat"
    end
  end

  def test_files_read_file
    mock_response = Minitest::Mock.new
    mock_response.expect(:body, "<h1>Hello</h1>")

    called_with = nil
    proxy_stub = lambda { |method:, path:, body: nil, headers: {}|
      called_with = { method: method, path: path, headers: headers }
      mock_response
    }

    @execd.stub(:proxy, proxy_stub) do
      content = @execd.files.read_file("/workspace/output/index.html")
      assert_equal "<h1>Hello</h1>", content
      assert_equal :get, called_with[:method]
      assert_equal "/files/download?path=%2Fworkspace%2Foutput%2Findex.html", called_with[:path]
    end
  end

  def test_files_search
    search_response = { "files" => [
      { "path" => "/workspace/output/index.html", "size" => 1234, "mode" => 644, "isDir" => false, "modTime" => "2026-05-26T10:00:00Z" },
      { "path" => "/workspace/output/assets", "size" => 0, "mode" => 755, "isDir" => true, "modTime" => "2026-05-26T10:00:00Z" }
    ] }.to_json

    mock_response = Minitest::Mock.new
    mock_response.expect(:body, search_response)

    @execd.stub(:proxy, mock_response) do
      files = @execd.files.search(path: "/workspace/output", pattern: "**/*")
      assert_equal 2, files.length
      assert_equal "/workspace/output/index.html", files[0].path
      assert_equal 1234, files[0].size
      refute files[0].is_dir
      assert files[1].is_dir
    end
  end

  # === Code Interpreter ===

  def test_code_interpreter_create_context
    mock_response = Minitest::Mock.new
    mock_response.expect(:body, { "contextId" => "ctx-abc", "language" => "python" }.to_json)

    @execd.stub(:proxy, mock_response) do
      context = @execd.code_interpreter.create_context(language: "python")
      assert_equal "ctx-abc", context.id
      assert_equal "python", context.language
    end
  end

  def test_code_interpreter_run_parses_sse
    sse_body = <<~SSE
      data: {"type":"stdout","text":"42\\n"}
      data: {"type":"execution_count","count":1}
      data: {"type":"execution_complete","executionTimeInMillis":100}
    SSE

    mock_response = Minitest::Mock.new
    mock_response.expect(:body, sse_body)

    @execd.stub(:proxy, mock_response) do
      result = @execd.code_interpreter.run("print(42)", context_id: "ctx-abc")
      assert_equal "42\n", result.stdout
      assert_equal "", result.stderr
      assert_nil result.error
      assert_equal 1, result.execution_count
      assert_equal 100, result.execution_time_ms
    end
  end

  def test_code_interpreter_run_captures_error
    sse_body = <<~SSE
      data: {"type":"stderr","text":"Traceback...\\n"}
      data: {"type":"error","text":"NameError: name 'x' is not defined"}
      data: {"type":"execution_complete","executionTimeInMillis":50}
    SSE

    mock_response = Minitest::Mock.new
    mock_response.expect(:body, sse_body)

    @execd.stub(:proxy, mock_response) do
      result = @execd.code_interpreter.run("print(x)", context_id: "ctx-abc")
      assert_equal "Traceback...\n", result.stderr
      assert_equal "NameError: name 'x' is not defined", result.error
    end
  end

  # === Ping ===

  def test_ping_success
    mock_response = Minitest::Mock.new
    mock_response.expect(:code, 200)

    @execd.stub(:proxy, mock_response) do
      assert @execd.ping
    end
  end

  def test_ping_failure
    @execd.stub(:proxy, ->(*) { raise OpenSandbox::Error, "connection refused" }) do
      refute @execd.ping
    end
  end
end

class ExecdStreamingTest < Minitest::Test
  def setup
    @execd = OpenSandbox::Execd.new(sandbox_id: "sbx-stream-test")
  end

  def test_code_interpreter_run_yields_stdout_chunks_as_events_arrive
    chunks = [
      "{\"type\":\"stdout\",\"text\":\"first\\n\"}\n",
      "{\"type\":\"stdout\",\"text\":\"second\\n\"}\n",
      "{\"type\":\"execution_complete\",\"execution_time\":10}\n"
    ]
    seen = []

    @execd.stub(:proxy_stream, ->(**_args, &block) { chunks.each { |chunk| block.call(chunk) } }) do
      result = @execd.code_interpreter.run("print('x')", context_id: "ctx", language: "python") do |event|
        seen << event
      end

      assert_equal ["first\n", "second\n"], seen.select { |e| e["type"] == "stdout" }.map { |e| e["text"] }
      assert_equal "first\nsecond\n", result.stdout
      assert_equal 10, result.execution_time_ms
    end
  end
end

class ExecdFilesMultipartEncodingTest < Minitest::Test
  def test_write_files_accepts_binary_data_with_utf8_path
    execd = OpenSandbox::Execd.new(sandbox_id: "sbx-binary-test")
    files = execd.files
    binary = "PK\x03\x04\x80".b
    entry = OpenSandbox::Execd::Files::WriteEntry.new(
      path: "/workspace/uploads/资产表.xlsx",
      data: binary,
      mode: 644
    )

    body = files.send(:build_multipart_body, [entry], "BOUNDARY")

    assert_equal Encoding::BINARY, body.encoding
    assert_includes body, binary
    assert_includes body.force_encoding(Encoding::UTF_8), "资产表.xlsx"
  end
end
