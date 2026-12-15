# frozen_string_literal: true

require "openssl"

module Msgmcp
  # Receiver-side verification of a webhook delivery (head 106).
  #
  # The signed content is "<Msgmcp-Timestamp>.<raw body>", HMAC-SHA256 keyed by the UTF-8 bytes
  # of the whole whsec_ secret. Msgmcp-Signature may carry several comma-separated
  # v1=<lowercase hex> entries; any matching v1 entry is accepted and other schemes are skipped.
  #
  # Everything that arrived with the request is untrusted, so a missing, oversized or malformed
  # header, a stale or future timestamp and a mismatch all answer false and never raise. Only the
  # caller's own misuse (a malformed secret, a non-String payload, a negative tolerance, or both
  # header forms at once) raises ValidationError, so a mis-copied secret surfaces as a defect.
  module Webhook
    DEFAULT_TOLERANCE = 300
    SECRET = /\Awhsec_[A-Za-z0-9_-]{43}\z/.freeze
    TIMESTAMP = /\A[0-9]{1,12}\z/.freeze
    ENTRY = /\Av1=([0-9a-f]{64})\z/.freeze
    MAXIMUM_HEADER = 2048

    module_function

    # Pass the raw body exactly as received, never a re-serialisation of parsed JSON. Headers
    # are matched case-insensitively; a Rack env's HTTP_MSGMCP_* keys are accepted too.
    def verify(payload:, secret:, signature: nil, timestamp: nil, headers: nil,
               tolerance_seconds: DEFAULT_TOLERANCE, now: nil)
      Validate.require!(secret.is_a?(String) && SECRET.match?(secret))
      Validate.require!(payload.is_a?(String))
      Validate.require!(tolerance_seconds.is_a?(Integer) && tolerance_seconds >= 0)
      unless headers.nil?
        Validate.require!(signature.nil? && timestamp.nil? && headers.respond_to?(:each_pair))
        signature = header(headers, "msgmcp-signature")
        timestamp = header(headers, "msgmcp-timestamp")
      end
      current = clock(now)
      return false unless timestamp.is_a?(String) && TIMESTAMP.match?(timestamp)
      return false unless signature.is_a?(String) && signature.length <= MAXIMUM_HEADER

      candidates = signature.split(",").filter_map { |entry| ENTRY.match(entry.strip)&.[](1) }
      return false if candidates.empty?

      expected = OpenSSL::HMAC.hexdigest("SHA256", secret.b, "#{timestamp}.".b + payload.b)
      # Every candidate is compared in constant time, and the signature is checked even for a
      # stale delivery, so timing does not reveal which check refused it.
      matched = candidates.map { |candidate| secure_compare(candidate, expected) }.any?
      matched && (current - timestamp.to_i).abs <= tolerance_seconds
    end

    def header(headers, name)
      rack = "HTTP_#{name.upcase.tr('-', '_')}"
      headers.each_pair do |key, value|
        key = key.to_s
        return value if key.downcase == name || key == rack
      end
      nil
    end

    def clock(now)
      return Time.now.to_i if now.nil?
      return now.to_i if now.is_a?(Time)

      Validate.require!(now.is_a?(Integer))
      now
    end

    def secure_compare(left, right)
      return false unless left.bytesize == right.bytesize

      if OpenSSL.respond_to?(:fixed_length_secure_compare)
        OpenSSL.fixed_length_secure_compare(left, right)
      else
        left.bytes.zip(right.bytes).reduce(0) { |acc, (a, b)| acc | (a ^ b) }.zero?
      end
    end
  end
end
