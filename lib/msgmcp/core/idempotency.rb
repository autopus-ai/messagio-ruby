# frozen_string_literal: true

require "securerandom"

module Msgmcp
  # The Idempotency-Key of one call. A required key (the message, billing and workspace writes)
  # is the caller's own, 1-128 visible ASCII, and a call without one is refused before anything
  # is sent. An optional key (the customer email writes) is 1-256 visible ASCII when the caller
  # supplies it; when the caller names none the SDK generates a lowercase UUID v4 for the call.
  # Every attempt of a retried call repeats the key; a failure after the key is fixed reports it
  # as idempotency_key so the caller can reconcile, or call again, with that key.
  module Idempotency
    REQUIRED_MAX = 128
    OPTIONAL_MAX = 256

    # A fresh lowercase UUID v4 from the operating system's CSPRNG.
    def self.generate
      SecureRandom.uuid
    end

    # The key op sends: the supplied one (checked), a generated one, or nil.
    def self.key_for(op, supplied)
      if op.idempotency == :optional
        supplied.nil? ? generate : Validate.visible(supplied, OPTIONAL_MAX)
      elsif op.idempotency
        Validate.visible(supplied, REQUIRED_MAX)
      else
        Msgmcp.fail!(ValidationError.new) unless supplied.nil?
        nil
      end
    end

    # Attaches key to every failure of the block except a local input refusal.
    def self.reporting(key)
      yield
    rescue Error => e
      e.idempotency_key = key unless key.nil? || e.is_a?(ValidationError)
      raise
    end
  end
end
