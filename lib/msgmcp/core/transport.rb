# frozen_string_literal: true

require "net/http"
require "openssl"
require "uri"

module Msgmcp
  # One HTTP exchange with the SDK's fixed rules. Net::HTTP never follows redirects; its
  # idempotent-request retry is switched off, compression is refused with an explicit identity
  # encoding, the body is bounded while it streams, and an overall deadline covers the call.
  #
  # An exchange is callable(method, url, headers, body, limit, deadline) -> [status, headers
  # (lower-cased), body]. The default sends one request with Net::HTTP; a test passes a fake.
  class Transport
    JSON_LIMIT = 65_536
    JSON_TYPE = %r{\Aapplication/json(?:\s*;.*)?\z}i.freeze
    LOOPBACK = %w[localhost 127.0.0.1 ::1 [::1]].freeze
    Response = Struct.new(:status, :headers, :body)

    # An explicit scheme://authority with no credentials, path, query or fragment. Plain HTTP is
    # allowed only for a literal loopback host.
    def self.origin(value)
      Msgmcp.fail!(ValidationError.new) unless value.is_a?(String) && value.match?(/\A[!-~]+\z/)
      uri = begin
        URI.parse(value)
      rescue URI::InvalidURIError
        Msgmcp.fail!(ValidationError.new)
      end
      valid = uri.is_a?(URI::HTTP) && uri.host && !uri.host.empty? && uri.userinfo.nil? && uri.query.nil? &&
              uri.fragment.nil? && ["", "/"].include?(uri.path) && uri.port.between?(1, 65_535) &&
              (uri.scheme == "https" || LOOPBACK.include?(uri.host))
      Msgmcp.fail!(ValidationError.new) unless valid
      value.chomp("/")
    end

    def self.base_headers(credential)
      headers = { "Accept" => "application/json", "Accept-Encoding" => "identity", "Cache-Control" => "no-store",
                  "User-Agent" => USER_AGENT }
      headers["Authorization"] = "Bearer #{credential}" unless credential.nil?
      headers
    end

    # The network exchange: one connection, no redirect, body bounded while it streams.
    def self.http_exchange(connect_timeout, timeout)
      lambda do |method, url, headers, body, limit, deadline|
        uri = URI.parse(url)
        http = Net::HTTP.new(uri.hostname, uri.port, nil)
        http.use_ssl = uri.scheme == "https"
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER if http.use_ssl?
        http.max_retries = 0
        # An attempt may have less than the whole timeout left of a retried call's deadline.
        remaining = [timeout, deadline - monotonic].min
        http.open_timeout = [connect_timeout, remaining].min
        http.read_timeout = remaining
        http.write_timeout = remaining if http.respond_to?(:write_timeout=)
        request = Net::HTTPGenericRequest.new(method, !body.nil?, true, uri.request_uri)
        headers.each { |name, value| request[name] = value }
        request.body = body unless body.nil?
        http.start { stream(http, request, limit, deadline) }
      end
    end

    def self.stream(http, request, limit, deadline)
      status = nil
      headers = {}
      chunks = +"".b
      http.request(request) do |response|
        status = response.code.to_i
        response.each_header { |name, value| headers[name.downcase] = value }
        Msgmcp.fail!(RedirectError.new(status)) if (300..399).cover?(status)
        Msgmcp.fail!(ProtocolError.new) if headers.key?("content-encoding")
        response.read_body do |chunk|
          Msgmcp.fail!(NetworkError.new) if monotonic > deadline
          chunks << chunk.b
          Msgmcp.fail!(ResponseTooLargeError.new) if chunks.bytesize > limit
        end
      end
      [status, headers, chunks]
    end

    # Runs one exchange and applies the framing rules every answer must meet.
    def self.exchange_once(exchange, method, url, headers, body, limit, timeout, now = monotonic)
      status, received, payload = exchange.call(method, url, headers, body, limit, now + timeout)
      payload = payload.b
      Msgmcp.fail!(RedirectError.new(status)) if (300..399).cover?(status)
      Msgmcp.fail!(ResponseTooLargeError.new) if payload.bytesize > limit
      Msgmcp.fail!(ProtocolError.new) if received.key?("content-encoding")
      length = received["content-length"]
      Msgmcp.fail!(ProtocolError.new) if length && length != payload.bytesize.to_s
      Response.new(status, received, payload)
    rescue Error
      raise
    rescue StandardError
      Msgmcp.fail!(NetworkError.new)
    end

    def self.monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def initialize(credential, timeout: Defaults::TIMEOUT, connect_timeout: 10, exchange: nil)
      valid = timeout.is_a?(Numeric) && timeout.positive? && timeout <= 600
      Msgmcp.fail!(ValidationError.new) unless valid
      @credential = credential
      @timeout = timeout.to_f
      @exchange = exchange || Transport.http_exchange([connect_timeout.to_f, @timeout].min, @timeout)
    end

    def inspect
      "#<Msgmcp::Transport credential=redacted>"
    end

    def request(url, method, body: nil, idempotency_key: nil, content_type: "application/json", limit: JSON_LIMIT)
      headers = Transport.base_headers(@credential)
      headers["Idempotency-Key"] = idempotency_key unless idempotency_key.nil?
      headers["Content-Type"] = content_type unless body.nil?
      Transport.exchange_once(@exchange, method, url, headers, body, limit, @timeout)
    end

    # A JSON exchange: framing, credential echo, hold and refusal mapping, then the status.
    def json(url, method, expected, body: nil, idempotency_key: nil, content_type: "application/json")
      response = request(url, method, body: body, idempotency_key: idempotency_key, content_type: content_type)
      Msgmcp.fail!(ProtocolError.new) unless JSON_TYPE.match?(response.headers["content-type"].to_s)
      Msgmcp.fail!(ProtocolError.new) if response.body.include?(@credential.b)
      value = JsonCodec.parse(response.body)
      held = Refusals.pending_approval(response.status, value)
      Msgmcp.fail!(held) if held
      Msgmcp.fail!(Refusals.http_error(response.status, value)) unless expected.include?(response.status)
      [response.status, value]
    end
  end
end
