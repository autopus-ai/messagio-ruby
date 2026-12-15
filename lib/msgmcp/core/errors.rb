# frozen_string_literal: true

module Msgmcp
  # Base of every SDK failure. An error never carries the API key, a URL, request data,
  # upstream prose or the original exception: only a closed kind, the HTTP status, a declared
  # refusal code and, when the server stated one, its request id. A network failure after a
  # mutation may have an unknown outcome; reconcile with the persisted idempotency key.
  class Error < StandardError
    attr_reader :kind, :status, :code, :request_id
    # The Idempotency-Key the failed call sent (the caller's or a generated one), else nil. It
    # deduplicates acceptance of a request; it does not make delivery exactly-once.
    attr_accessor :idempotency_key
    # How many attempts the call started, on a failure of a generated operation.
    attr_accessor :attempts

    def initialize(kind, status = nil, code = nil, request_id = nil)
      super("msgmcp #{kind} error")
      @kind = kind
      @status = status
      @code = code || kind.to_s
      @request_id = request_id
      @idempotency_key = nil
      @attempts = nil
    end

    def inspect
      "#<#{self.class.name} kind=#{kind} status=#{status.inspect} code=#{code}>"
    end
  end

  # The caller's input was refused locally; nothing was sent.
  class ValidationError < Error
    def initialize(code = nil)
      super(:validation, nil, code)
    end
  end

  # The server answered with a refusal status. envelope names the body shape (p1 flat, p2
  # nested, error_string) when one was recognised; retry_after carries a Retry-After header in
  # whole seconds. no_retry records a P1 guidance of retryable false, the one guidance value the
  # client obeys.
  class HttpError < Error
    attr_accessor :envelope, :retry_after, :no_retry
    attr_writer :request_id

    def initialize(status, code = nil, request_id = nil)
      super(:http, status, code || "http_error", request_id)
      @envelope = nil
      @retry_after = nil
      @no_retry = false
    end
  end

  # No answer arrived. After a mutation the outcome is unknown; do not mint a new key.
  class NetworkError < Error
    def initialize
      super(:network)
    end
  end

  # The answer did not match the declared contract (shape, size, framing or encoding).
  class ProtocolError < Error
    def initialize(code = nil, status = nil)
      super(:protocol, status, code)
    end
  end

  # A 3xx answer: redirects are never followed, so nothing else was requested.
  class RedirectError < ProtocolError
    def initialize(status)
      super("redirect", status)
    end
  end

  # The answer exceeded the operation's response byte cap and was abandoned.
  class ResponseTooLargeError < ProtocolError
    def initialize
      super("response_too_large")
    end
  end

  # The body is not strict JSON of the declared shape (code: duplicate_key, depth_exceeded,
  # token_limit, invalid_json or shape).
  class DecodeError < ProtocolError
    def initialize(code = "invalid_json")
      super(code)
    end
  end

  # The workspace has not opted in to message body search; the query itself was valid.
  class BodySearchNotEnabledError < HttpError; end

  # 추가인증 is needed before this sender can send; reason says why.
  class SendAuthRequiredError < HttpError
    attr_reader :reason, :sender_id, :bulk

    def initialize(status, reason, sender_id, bulk, request_id = nil)
      super(status, "send_auth_required", request_id)
      @reason = reason
      @sender_id = sender_id
      @bulk = bulk
    end
  end

  # A 202 that is a hold, not an acceptance: nothing was sent until an OWNER or ADMIN approves.
  class PostApprovalPendingError < HttpError
    attr_reader :approval_id, :expires_at, :replayed

    def initialize(approval_id, expires_at, replayed)
      super(202, "post_approval_pending")
      @approval_id = approval_id
      @expires_at = expires_at
      @replayed = replayed
    end
  end

  # The edge refused a request from outside the allowed countries.
  class ForeignAccessDeniedError < HttpError
    attr_reader :reason

    def initialize(status, reason)
      super(status, "foreign_access_denied")
      @reason = reason
    end
  end

  # Maps refusal bodies in every envelope the product uses (mirrors packages/sdk/src/errors.ts).
  module Refusals
    IDENT = /\A[!-~]{1,128}\z/.freeze
    REASON = /\A[a-z_]{1,32}\z/.freeze
    P5_CODES = %w[
      message_export_limit body_search_not_enabled validation_failed invalid_utf8 body_required
      sms_body_too_large message_body_too_large title_too_large type_content_mismatch variable_invalid
      variable_missing variable_unused media_invalid unsupported_scope unauthorized authentication_busy
      insufficient_scope not_found method_not_allowed idempotency_conflict sender_version_conflict
      suppression_version_conflict suppression_release_forbidden sender_not_approved
      sender_review_not_approved sender_blocked recipient_suppressed product_not_found rate_not_found
      money_overflow quote_expired insufficient_funds not_ready media_contract_unavailable
      policy_unavailable billing_busy internal_error rate_limited compliance_overloaded content_blocked
      content_held content_hold_failed
    ].freeze
    GATE_CODES = %w[
      send_auth_required mfa_required step_up_required identity_verification_required
      credential_binding_mismatch unbound_credential_blocked connector_approval_pending
      connector_send_blocked post_approval_conflict post_approval_rate_limited send_body_unreadable
      send_body_too_large send_sender_required send_body_noncanonical step_up_unavailable
    ].freeze
    EDGE_CODES = %w[foreign_access_denied foreign_access_unavailable].freeze

    module_function

    def ident(value)
      value.is_a?(String) && IDENT.match?(value) ? value : nil
    end

    def reason(value)
      value.is_a?(String) && REASON.match?(value) ? value : nil
    end

    # A held send's 202 as the typed error, or nil when the answer is not a hold.
    def pending_approval(status, body)
      return nil unless status == 202 && body.is_a?(Hash) && body["status"] == "post_approval_pending"

      approval = ident(body["approval_id"])
      expires = body["expires_at"]
      raise ProtocolError if approval.nil? || !expires.is_a?(String) || expires.length > 64

      PostApprovalPendingError.new(approval, expires, body["replayed"] == true)
    end

    TOKEN = /\A[a-z][a-z0-9_]{0,63}\z/.freeze

    # known: the codes a caller accepts; nil (an operation that declares none) accepts any
    # bounded code token. Gate codes are always accepted.
    def known?(code, known)
      return false unless code.is_a?(String)

      GATE_CODES.include?(code) || (known.nil? ? TOKEN.match?(code) : known.include?(code))
    end

    def http_error(status, body, known = P5_CODES)
      error = classify(status, body, known)
      if body.is_a?(Hash)
        inner = body["error"]
        error.envelope = if inner.is_a?(Hash) then "p2"
                         elsif inner.is_a?(String) then "error_string"
                         elsif p1?(body) then "p1"
                         end
      end
      error
    end

    # http_error plus the transport facts: X-Request-Id when the body named none, Retry-After.
    def refusal(status, body, headers, known)
      error = http_error(status, body, known)
      error.request_id = ident(headers["x-request-id"]) if error.request_id.nil?
      after = headers["retry-after"].to_s
      error.retry_after = after.to_i if after.match?(/\A[0-9]{1,9}\z/)
      error.no_retry = error.envelope == "p1" && body["retryable"] == false
      error
    end

    def classify(status, body, known)
      return HttpError.new(status) unless body.is_a?(Hash)

      inner = body["error"]
      return edge(status, inner, body) if inner.is_a?(String) && EDGE_CODES.include?(inner)
      return nested(status, inner, known) if inner.is_a?(Hash)

      # The flat public envelope: code and message plus the optional P1 members only.
      code = body["code"]
      return HttpError.new(status) unless p1?(body) && known?(code, known)

      HttpError.new(status, code, ident(body["request_id"]))
    end

    # impact, next_action, actor, retryable and retry_after_seconds are the email guidance;
    # they only keep the body P1, their values are not kept.
    P1_OPTIONAL = { "field" => String, "reason" => String, "index" => Integer, "request_id" => String,
                    "impact" => String, "next_action" => String, "actor" => String,
                    "retryable" => [TrueClass, FalseClass], "retry_after_seconds" => Integer }.freeze

    # Whether body is a flat P1 envelope; any other member or a wrong type means it is not.
    def p1?(body)
      message = body["message"]
      return false unless body["code"].is_a?(String) && message.is_a?(String) && !message.empty?

      body.all? do |name, value|
        next true if %w[code message].include?(name)

        kind = P1_OPTIONAL[name]
        !kind.nil? && Array(kind).any? { |type| value.is_a?(type) } && (kind != Integer || value >= 0)
      end
    end

    def edge(status, code, body)
      return HttpError.new(status, code) unless code == "foreign_access_denied"

      ForeignAccessDeniedError.new(status, reason(body["reason"]))
    end

    def nested(status, inner, known = P5_CODES)
      code = inner["code"]
      request_id = ident(inner["request_id"])
      if code == "send_auth_required"
        return SendAuthRequiredError.new(status, reason(inner["reason"]), ident(inner["sender_id"]),
                                         inner["bulk"] == true, request_id)
      end
      return HttpError.new(status, nil, request_id) unless known?(code, known)
      return BodySearchNotEnabledError.new(status, code, request_id) if code == "body_search_not_enabled"

      HttpError.new(status, code, request_id)
    end
  end
end
