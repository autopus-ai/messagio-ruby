# frozen_string_literal: true

require "securerandom"
require "time"

module Msgmcp
  # One contract operation. results maps a status ("200", "2XX") to a descriptor or to :empty
  # / :bytes; codes are the refusal codes it declares (empty: any code token).
  Operation = Struct.new(:id, :name, :method, :path, :origin, :credential, :path_params, :query, :headers, :body,
                         :body_required, :results, :idempotency, :pending, :workspace, :codes, :credential_query,
                         :bounds, :retry, keyword_init: true) do
    def initialize(**)
      super
      self.path_params ||= []
      self.query ||= []
      self.headers ||= []
      self.results ||= {}
      self.bounds ||= {}
      self.codes ||= ""
      self.retry ||= "never"
      OPERATIONS[id] = self
      freeze
    end
  end
  OPERATIONS = {}

  Param = Struct.new(:wire, :name, :type, :required)
  # One multipart/form-data part.
  Part = Struct.new(:name, :content_type, :data, :filename, keyword_init: true)

  # The runtime generated operation methods call: binds origins, credentials and the workspace,
  # escapes the path, encodes query and body once per call, sends it and decodes the declared
  # result. A call the contract marks safe may repeat under the rule in retry.rb, always with the
  # same key and bytes. Nothing here follows a redirect; a held send raises
  # PostApprovalPendingError and a refusal raises HttpError with code, envelope, request id and
  # Retry-After seconds.
  class ApiBase
    # The answer cap, nesting depth and attempt timeout are generated: every SDK shares them.
    DEFAULT_RESPONSE_LIMIT = Defaults::RESPONSE_LIMIT
    DEFAULT_DEPTH = Defaults::DEPTH
    DEFAULT_TIMEOUT = Defaults::TIMEOUT
    UNRESERVED = /[^A-Za-z0-9\-._~]/.freeze

    def self.escape(value)
      valid = value.is_a?(String) && !["", ".", ".."].include?(value) && value.bytesize <= 1024 &&
              !JsonCodec.utf8(value).nil?
      Msgmcp.fail!(ValidationError.new) unless valid
      value.b.gsub(UNRESERVED) { |c| format("%%%02X", c.ord) }
    end

    def initialize(public_origin: nil, p5_origin: nil, crm_ingest_origin: nil, api_key: nil, ingest_key: nil,
                   publishable_key: nil, workspace_id: nil, timeout: DEFAULT_TIMEOUT, exchange: nil,
                   max_retries: Retry::DEFAULT_MAX_RETRIES, total_timeout: Retry::DEFAULT_TOTAL_TIMEOUT, clock: nil)
      @origins = { "public" => public_origin, "p5" => p5_origin, "crm_ingest" => crm_ingest_origin }
                 .compact.transform_values { |value| Transport.origin(value) }
      @credentials = { "api_key" => api_key, "crm_ingest_key" => ingest_key, "crm_publishable_key" => publishable_key }
                     .compact.transform_values { |value| Validate.visible(value, 512) }
      ApiBase.escape(workspace_id) unless workspace_id.nil?
      @workspace = workspace_id
      Msgmcp.fail!(ValidationError.new) unless timeout.is_a?(Numeric) && timeout.positive? && timeout <= 600
      @timeout = timeout.to_f
      @exchange = exchange || Transport.http_exchange([10.0, @timeout].min, @timeout)
      # max_retries 0-5 and total_timeout (0, 90] seconds are checked when a call uses them.
      @max_retries = max_retries
      @total_timeout = total_timeout
      @clock = clock
    end

    def inspect
      "#<#{self.class.name} credentials=redacted>"
    end

    def call_operation(op, path, query, body = nil, idempotency_key = nil, headers = nil, max_retries: nil)
      key = Idempotency.key_for(op, idempotency_key)
      Idempotency.reporting(key) do
        status, value = send_call(op, path, query, body, key, headers, false, max_retries)
        kind = result_of(op, status)
        %i[empty bytes].include?(kind) ? value : Codec.decode(kind, value)
      end
    end

    # Sends op and answers [status, JSON value | bytes | nil] with the same rules as a
    # generated method. Hand-written methods pass an encoded [bytes, content type] body and
    # query strings they already checked, then project the JSON themselves.
    def call_raw(op, path, query, body = nil, idempotency_key = nil, headers = nil, encoded: true)
      key = Idempotency.key_for(op, idempotency_key)
      Idempotency.reporting(key) { send_call(op, path, query, body, key, headers, encoded, nil) }
    end

    private

    def send_call(op, path, query, body, key, headers, encoded, max_retries)
      run = Retry::Run.new(op, @timeout, @max_retries, @total_timeout, max_retries, @clock)
      url, sent, payload = build(op, path, query, body, key, headers, encoded)
      run.drive { |timeout| attempt(op, url, sent, payload, timeout, run.clock) }
    end

    def attempt(op, url, sent, payload, timeout, clock)
      limit = op.bounds.fetch("maxResponseBytes", DEFAULT_RESPONSE_LIMIT)
      response = Transport.exchange_once(@exchange, op.method, url, sent, payload, limit, timeout, clock.now)
      status = response.status
      success = status.between?(200, 299)
      kind = success ? result_of(op, status) : nil
      return [status, response.body] if kind == :bytes
      return [status, nil] if kind == :empty

      value = decode_body(op, response, success)
      Msgmcp.fail!(ProtocolError.new) if @credentials.values.any? { |c| response.body.include?(c.b) }
      held = Refusals.pending_approval(status, value)
      Msgmcp.fail!(held) if held
      unless success
        Msgmcp.fail!(Refusals.refusal(status, value, response.headers, op.codes.empty? ? nil : op.codes.split))
      end
      [status, value]
    end

    def result_of(op, status)
      op.results[status.to_s] || op.results["2XX"] || Msgmcp.fail!(ProtocolError.new)
    end

    def decode_body(op, response, success)
      unless Transport::JSON_TYPE.match?(response.headers["content-type"].to_s)
        Msgmcp.fail!(ProtocolError.new) if success
        return nil
      end
      JsonCodec.parse(response.body, fractions: true, max_depth: op.bounds.fetch("maxResponseJsonDepth", DEFAULT_DEPTH),
                                     max_tokens: op.bounds["maxResponseJsonTokens"])
    end

    def build(op, path, query, body, idempotency_key, extra, encoded)
      base = @origins[op.origin]
      credential = @credentials[op.credential]
      Msgmcp.fail!(ValidationError.new) if base.nil? || credential.nil? || (op.workspace && @workspace.nil?)
      target = op.workspace ? op.path.sub("{workspace_id}", ApiBase.escape(@workspace)) : op.path
      op.path_params.each do |param|
        target = target.sub("{#{param.wire}}", ApiBase.escape(Codec.encode(param.type, path[param.wire])))
      end
      values = encoded ? query.dup : query_values(op, query)
      headers = Transport.base_headers(op.credential_query ? nil : credential)
      values[op.credential_query] = credential if op.credential_query
      op.headers.each do |param|
        value = (extra || {})[param.wire]
        headers[param.wire] = Validate.visible(Codec.encode(param.type, value), 1024) unless value.nil?
      end
      headers["Idempotency-Key"] = idempotency_key unless idempotency_key.nil?
      payload = payload(op, body, encoded, headers)
      Msgmcp.fail!(ValidationError.new) if payload && payload.bytesize > op.bounds.fetch("maxBodyBytes", 1 << 30)
      url = base + target
      url += "?#{values.map { |k, v| "#{ApiBase.escape(k)}=#{ApiBase.escape(v)}" }.join('&')}" unless values.empty?
      [url, headers, payload]
    end

    def query_values(op, query)
      op.query.each_with_object({}) do |param, out|
        value = query[param.wire]
        if value.nil?
          Msgmcp.fail!(ValidationError.new) if param.required
          next
        end
        out[param.wire] = query_value(param, value)
      end
    end

    def query_value(param, value)
      return Validate.time(value) if value.is_a?(Time)

      Codec.encode(param.type, value)
      case value
      when true, false, Integer, String then value.to_s
      when Float then JsonCodec.write(value)
      else Msgmcp.fail!(ValidationError.new)
      end
    end

    def payload(op, body, encoded, headers)
      if body.nil?
        Msgmcp.fail!(ValidationError.new) if op.body_required
        return nil
      end
      payload, content_type = if encoded then body
                              elsif op.body == :multipart then ApiBase.multipart(body)
                              elsif op.body == :binary then ApiBase.binary(body)
                              else [JsonCodec.canonical(Codec.encode(op.body, body)), "application/json"]
                              end
      headers["Content-Type"] = content_type
      payload.b
    end

    MEDIA_TYPE = %r{\A[A-Za-z0-9!#$&^_.+-]{1,64}/[A-Za-z0-9!#$&^_.+-]{1,64}(?:; ?[A-Za-z0-9_.-]{1,32}=[A-Za-z0-9_.-]{1,64}){0,4}\z}

    # The one part of a binary upload (an image) sent as the raw body with its own content type;
    # its name and file name are not sent.
    def self.binary(parts)
      Msgmcp.fail!(ValidationError.new) unless parts.is_a?(Array) && parts.length == 1 && parts.all?(Part)
      part = parts.first
      # The media type may carry parameters, e.g. text/csv; charset=utf-8.
      Msgmcp.fail!(ValidationError.new) unless part.content_type.is_a?(String) && MEDIA_TYPE.match?(part.content_type)
      Msgmcp.fail!(ValidationError.new) unless part.data.is_a?(String)
      [part.data.b, part.content_type]
    end

    # A multipart/form-data body with a boundary that occurs in no part.
    def self.multipart(parts)
      Msgmcp.fail!(ValidationError.new) unless parts.is_a?(Array) && !parts.empty? && parts.all?(Part)
      parts.each do |part|
        Validate.visible(part.name, 64)
        Validate.visible(part.content_type, 128)
        Msgmcp.fail!(ValidationError.new) if !part.data.is_a?(String) || part.name.match?(/["\\]/)
      end
      boundary = "msgmcp-#{SecureRandom.hex(16)}"
      boundary = "msgmcp-#{SecureRandom.hex(16)}" while parts.any? { |p| p.data.b.include?(boundary) }
      out = +"".b
      parts.each do |part|
        disposition = %(form-data; name="#{part.name}")
        disposition += %(; filename="#{Validate.visible(part.filename, 128)}") unless part.filename.nil?
        out << "--#{boundary}\r\nContent-Disposition: #{disposition}\r\nContent-Type: #{part.content_type}\r\n\r\n".b
        out << part.data.b << "\r\n".b
      end
      [out << "--#{boundary}--\r\n".b, "multipart/form-data; boundary=#{boundary}"]
    end
  end
end
