# frozen_string_literal: true

module Msgmcp
  # One ingest POST with the contract's opt-in retry rule. The listener answers a 200
  # ingest_result or the nested {"error":{"code","message"}} envelope; only a code from the
  # contract's errors table is surfaced and the message is dropped because it may echo request
  # content. A rejection index outside the request it answers is a ProtocolError.
  class CrmTransport
    ERROR_CODES = %w[
      validation_failed invalid_json invalid_event_name invalid_event_id invalid_anonymous_id invalid_user_id
      invalid_timestamp identity_missing properties_invalid properties_too_large traits_invalid trait_reserved
      consent_invalid context_invalid context_too_large item_invalid too_old attribute_unregistered
      attribute_limit_reached event_name_blocked event_name_limit_reached event_name_unregistered unauthorized
      identity_token_invalid forbidden origin_not_allowed app_id_not_allowed identity_token_required
      consent_not_allowed consent_wording_required not_found method_not_allowed event_id_conflict crm_identity_conflict profile_erasing
      phone_unlink_denied_consent payload_too_large batch_too_large unsupported_media_type rate_limited crm_quota_exceeded profile_cap_reached
      internal_error crm_unavailable
    ].freeze
    REJECTION_CODES = %w[
      item_invalid invalid_event_id invalid_timestamp invalid_anonymous_id invalid_user_id identity_missing
      invalid_event_name properties_invalid properties_too_large traits_invalid trait_reserved consent_invalid
      context_invalid context_too_large identity_token_required consent_not_allowed consent_wording_required too_old event_id_conflict
      dropped_consent attribute_unregistered attribute_limit_reached event_name_blocked event_name_limit_reached
      event_name_unregistered crm_identity_conflict profile_erasing profile_cap_reached
      phone_unlink_denied_consent
    ].freeze
    MAX_DELAY = 60.0

    # Seconds to wait: min(60, 2^attempt) with equal jitter, at least Retry-After, capped at 60.
    def self.backoff(attempt, random, retry_after = 0.0)
      delay = [MAX_DELAY, 2.0**[attempt, 16].min].min
      [MAX_DELAY, [(delay / 2) + (random * delay / 2), retry_after].max].min
    end

    # An object carrying every named member; members it does not name are tolerated.
    def self.exact?(value, keys)
      value.is_a?(Hash) && keys.all? { |key| value.key?(key) }
    end

    def self.error_code(body)
      inner = exact?(body, ["error"]) ? body["error"] : nil
      return nil unless exact?(inner, %w[code message]) && inner["message"].is_a?(String)

      ERROR_CODES.include?(inner["code"]) ? inner["code"] : nil
    end

    def self.count(value, maximum)
      Msgmcp.fail!(ProtocolError.new) unless value.is_a?(Integer) && value.between?(0, maximum)
      value
    end

    def self.result(body, items)
      valid = exact?(body, %w[accepted duplicate rejected]) && body["rejected"].is_a?(Array) &&
              body["rejected"].size <= items
      Msgmcp.fail!(ProtocolError.new) unless valid
      accepted = count(body["accepted"], items)
      duplicate = count(body["duplicate"], items)
      rows = body["rejected"].map do |row|
        Msgmcp.fail!(ProtocolError.new) unless exact?(row, %w[index code]) && REJECTION_CODES.include?(row["code"])
        CrmRejection.new(index: count(row["index"], items - 1), code: row["code"])
      end
      Msgmcp.fail!(ProtocolError.new) if accepted + duplicate + rows.size > items
      [accepted, duplicate, rows]
    end

    def initialize(base, key, http, max_retries, sleeper, random)
      @base = base
      @key = key
      @http = http
      @max_retries = max_retries
      @sleeper = sleeper
      @random = random
    end

    def inspect
      "#<Msgmcp::CrmTransport credential=redacted>"
    end

    # Sends one body; the builder runs per attempt so sent_at states that attempt's moment.
    def post(path, items, &body)
      attempt = 0
      loop do
        status, value, retry_after = attempt_once(path, body.call)
        return self.class.result(value, items) if status == 200

        code = value.nil? ? nil : self.class.error_code(value)
        # A 429 profile_cap_reached is that item's rejection, not back-pressure.
        retryable = status.nil? || (status == 429 && code != "profile_cap_reached") || status >= 500
        if !retryable || attempt >= @max_retries
          Msgmcp.fail!(NetworkError.new) if status.nil?
          Msgmcp.fail!(HttpError.new(status, code))
        end
        @sleeper.call(self.class.backoff(attempt, @random.call, retry_after))
        attempt += 1
      end
    end

    private

    def attempt_once(path, body)
      response = begin
        @http.request(@base + path, "POST", body: body)
      rescue NetworkError
        return [nil, nil, 0.0]
      end
      header = response.headers["retry-after"].to_s
      retry_after = header.match?(/\A[0-9]{1,6}\z/) ? header.to_f : 0.0
      begin
        Msgmcp.fail!(ProtocolError.new) unless Transport::JSON_TYPE.match?(response.headers["content-type"].to_s)
        Msgmcp.fail!(ProtocolError.new) if response.body.include?(@key.b)
        [response.status, JsonCodec.parse(response.body), retry_after]
      rescue Error
        # An intermediary's 429 or 5xx often carries an HTML page; it is still retryable.
        raise unless response.status == 429 || response.status >= 500

        [response.status, nil, retry_after]
      end
    end
  end
end
