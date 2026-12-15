# frozen_string_literal: true

require "time"

module Msgmcp
  # Local CRM item checks in the contract's x-rejection-precedence order, so an item this
  # client refuses carries exactly the code the server would answer. The shared vectors under
  # contracts/v1/crm-vectors pin every rule; the server stays authoritative. Items are Hashes
  # with String keys, exactly as they travel on the wire.
  module CrmValidation
    EVENT_NAME = /\A[a-z][a-z0-9_.:]{0,63}\z/.freeze
    EVENT_ID = /\A[!-~]{1,128}\z/.freeze
    ANONYMOUS_ID = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/.freeze
    USER_ID = /\A[^\x00-\x1f\x7f]{1,128}\z/.freeze
    TIMESTAMP = /\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,3})?Z\z/.freeze
    PROPERTY_KEY = /\A[A-Za-z0-9_.:-]{1,64}\z/.freeze
    TRAIT_KEY = /\A[a-z][a-z0-9_]{0,39}\z/.freeze
    PII = /(\A|[_.:-])(phone|mobile|tel|email|mail|rrn|jumin|ssn|card|password|passwd)([_.:-]|\z)/i.freeze
    RESERVED = %w[email name external_id].freeze
    KEYS = {
      "track" => %w[type event_id event anonymous_id user_id timestamp properties context],
      "identify" => %w[type event_id anonymous_id user_id timestamp traits consent context]
    }.freeze
    CONTEXT = { "library" => %w[name version], "app" => %w[id version build], "os" => %w[name version] }.freeze

    module_function

    def text?(value)
      !JsonCodec.utf8(value).nil?
    end

    def matches?(pattern, value)
      text?(value) && pattern.match?(value)
    end

    def json_bytes(value)
      JsonCodec.write(value).bytesize
    end

    def valid_event_name?(name)
      matches?(EVENT_NAME, name) && !name.match?(/[0-9]{6}/)
    end

    # Advice for a caller's own lint: the key looks like personal data. Nothing blocks on it.
    def pii_hint?(key)
      PII.match?(key)
    end

    def scalar?(value)
      value.nil? || value == true || value == false || text?(value) || JsonCodec.finite_number?(value)
    end

    # Depth counts the properties object as 1 and each nested container as one more level.
    def property?(value, depth)
      return value.bytesize <= 1024 if text?(value)
      return true if scalar?(value)
      return false if depth >= 2
      return value.size <= 64 && value.all? { |item| property?(item, depth + 1) } if value.is_a?(Array)

      value.is_a?(Hash) && object?(value, depth + 1)
    end

    def object?(value, depth)
      value.size <= 64 && value.all? { |key, item| matches?(PROPERTY_KEY, key) && property?(item, depth) }
    end

    def properties(value)
      return "properties_invalid" unless value.is_a?(Hash) && object?(value, 1)

      json_bytes(value) > 8192 ? "properties_too_large" : nil
    end

    # A secret key's identify may carry traits.email (a non-empty string, or null to remove the
    # address) where the email channel runs; a publishable key's is reserved
    # (x-semantics.email_trait).
    def traits(value, secret)
      return "traits_invalid" unless value.is_a?(Hash) && value.size <= 100

      value.each do |key, item|
        return "traits_invalid" unless matches?(TRAIT_KEY, key) && scalar?(item)
        return "traits_invalid" if item.is_a?(String) && item.length > 256
      end
      email = value["email"]
      return "traits_invalid" if secret && !email.nil? && (!email.is_a?(String) || email.empty?)

      value.keys.any? { |key| RESERVED.include?(key) && !(secret && key == "email") } ? "trait_reserved" : nil
    end

    def consent(value)
      valid = value.is_a?(Hash) && !value.empty? && value.all? do |key, item|
        %w[analytics marketing].include?(key) && %w[GRANTED DENIED].include?(item)
      end
      valid ? nil : "consent_invalid"
    end

    def short?(value)
      text?(value) && value.length <= 64
    end

    def context(value)
      return "context_invalid" unless value.is_a?(Hash)

      value.each do |key, item|
        if %w[locale timezone].include?(key)
          return "context_invalid" unless short?(item)

          next
        end
        fields = CONTEXT[key]
        return "context_invalid" unless fields && item.is_a?(Hash)
        return "context_invalid" unless item.all? { |field, entry| fields.include?(field) && short?(entry) }
        return "context_invalid" if key == "library" && !(present?(item["name"]) && present?(item["version"]))
      end
      json_bytes(value) > 1024 ? "context_too_large" : nil
    end

    def present?(value)
      value.is_a?(String) && !value.empty?
    end

    def parse_instant(value)
      Time.iso8601(value).utc
    end

    def timestamp?(value)
      return false unless matches?(TIMESTAMP, value)

      parse_instant(value)
      true
    rescue ArgumentError
      false
    end

    # The first refusal in precedence order, or nil. mode is "secret" or "client".
    def validate(item, mode: "secret", identity_token: false)
      return "item_invalid" unless item.is_a?(Hash) && KEYS.key?(item["type"])
      return "item_invalid" unless item.keys.all? { |key| KEYS[item["type"]].include?(key) }
      return "invalid_event_id" unless matches?(EVENT_ID, item["event_id"])
      return "invalid_timestamp" unless timestamp?(item["timestamp"])

      anonymous = item.key?("anonymous_id")
      user = item.key?("user_id")
      return "invalid_anonymous_id" if anonymous && !matches?(ANONYMOUS_ID, item["anonymous_id"])
      return "invalid_user_id" if user && !matches?(USER_ID, item["user_id"])
      return "identity_missing" unless anonymous || user

      code = shape(item, mode != "client")
      return code if code

      client(item, user, identity_token) if mode == "client"
    end

    def shape(item, secret)
      checks = if item["type"] == "track"
                 [-> { valid_event_name?(item["event"]) ? nil : "invalid_event_name" },
                  -> { item.key?("properties") ? properties(item["properties"]) : nil }]
               else
                 [-> { item.key?("traits") ? traits(item["traits"], secret) : nil },
                  -> { item.key?("consent") ? consent(item["consent"]) : nil }]
               end
      checks << -> { item.key?("context") ? context(item["context"]) : nil }
      checks.each do |check|
        code = check.call
        return code if code
      end
      nil
    end

    def client(item, user, identity_token)
      return "identity_token_required" if (user || item.key?("traits")) && !identity_token

      consent = item["consent"]
      consent.is_a?(Hash) && consent["marketing"] == "GRANTED" ? "consent_not_allowed" : nil
    end
  end
end
