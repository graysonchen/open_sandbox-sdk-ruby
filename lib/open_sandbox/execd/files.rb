# frozen_string_literal: true

require "base64"
require "cgi"
require "json"
require "securerandom"

module OpenSandbox
  class Execd
    class Files
      FileInfo = Data.define(:path, :size, :mode, :is_dir, :mod_time)
      WriteEntry = Data.define(:path, :data, :mode)

      def initialize(execd)
        @execd = execd
      end

      # Write one or more files into the sandbox.
      def write_files(entries)
        boundary = "----OpenSandboxRuby#{SecureRandom.hex(12)}"
        body = build_multipart_body(entries, boundary)
        response = @execd.proxy(
          method: :post,
          path: "/files/upload",
          raw_body: body,
          headers: { "Content-Type" => "multipart/form-data; boundary=#{boundary}" }
        )
        response.code >= 200 && response.code < 300
      end

      # Read a file from the sandbox.
      def read_file(path)
        response = @execd.proxy(
          method: :get,
          path: "/files/download?path=#{escape(path)}"
        )
        response.body
      end

      # Search for files matching a pattern.
      def search(path:, pattern: "*")
        response = @execd.proxy(
          method: :get,
          path: "/files/search?path=#{escape(path)}&pattern=#{escape(pattern)}"
        )
        data = JSON.parse(response.body)
        files = data.is_a?(Array) ? data : (data["files"] || [])
        files.map do |f|
          FileInfo.new(
            path: f["path"],
            size: f["size"],
            mode: f["mode"],
            is_dir: f["isDir"],
            mod_time: f["modTime"]
          )
        end
      end

      # Get file metadata.
      def info(path)
        response = @execd.proxy(
          method: :get,
          path: "/files/info?path=#{escape(path)}"
        )
        data = JSON.parse(response.body)
        FileInfo.new(
          path: data["path"],
          size: data["size"],
          mode: data["mode"],
          is_dir: data["isDir"],
          mod_time: data["modTime"]
        )
      end

      # Delete files.
      def delete(paths)
        @execd.proxy(method: :delete, path: "/files", body: { paths: paths })
      end

      # Create directories (mkdir -p semantics).
      def mkdir(paths, mode: 755)
        body = paths.to_h { |path| [ path, { mode: mode } ] }
        @execd.proxy(method: :post, path: "/directories", body: body)
      end

      private

      def build_multipart_body(entries, boundary)
        body = +"".b
        entries.each do |entry|
          metadata = { path: entry.path, mode: entry.mode || 644 }.to_json
          data = entry.data.to_s.b

          append_binary(body, "--#{boundary}\r\n")
          append_binary(body, "Content-Disposition: form-data; name=\"metadata\"; filename=\"metadata\"\r\n")
          append_binary(body, "Content-Type: application/json\r\n\r\n")
          append_binary(body, metadata)
          append_binary(body, "\r\n")

          append_binary(body, "--#{boundary}\r\n")
          append_binary(body, "Content-Disposition: form-data; name=\"file\"; filename=\"#{File.basename(entry.path)}\"\r\n")
          append_binary(body, "Content-Type: application/octet-stream\r\n\r\n")
          body << data
          append_binary(body, "\r\n")
        end
        append_binary(body, "--#{boundary}--\r\n")
        body
      end

      def append_binary(body, value)
        body << value.to_s.b
      end

      def escape(value)
        CGI.escape(value.to_s)
      end
    end
  end
end
