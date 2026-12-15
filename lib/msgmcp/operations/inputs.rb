# frozen_string_literal: true

module Msgmcp
  # Operation request bodies and query values, built on the core checks in Validate (whose
  # helpers are callable here as Inputs.visible, Inputs.segment and so on).
  module Inputs
    VARIABLE = /\A[A-Za-z][A-Za-z0-9_]{0,31}\z/.freeze
    WALLET_CURSOR = /\A[A-Za-z0-9_-]{1,512}\z/.freeze
    REQUEST_TYPES = %w[SMS LMS MMS AUTO].freeze
    CHANNELS = %w[SMS LMS MMS ALIMTALK FRIENDTALK RCS NAVERTALK].freeze
    STATES = %w[accepted dispatching provider_accepted sent delivered failed delivery_unknown].freeze
    QUOTE_PRODUCTS = %w[message.sms message.lms].freeze
    AD_COMPOSE_MODES = %w[auto manual].freeze
    NIGHT_POLICIES = %w[defer refuse allow].freeze

    Validate::HELPERS.each do |name|
      define_singleton_method(name) { |*args| Validate.public_send(name, *args) }
    end

    module_function

    def variable_set(values)
      values = (values || {}).to_h { |key, value| [key.to_s, value] }
      require!(values.size <= 16)
      values.each do |key, value|
        require!(VARIABLE.match?(key))
        text(value, 512, false)
      end
      values
    end

    # The send/preview body of either addressing form, at most 16 KiB.
    # ad_compose, ad_sender_name and night_policy are ADVERTISEMENT only; nil means the server default.
    def composition(sender_id:, body:, recipient: nil, recipients: nil, variables: nil, title: nil, asset_id: nil,
                    classification: "TRANSACTIONAL", mode: "NORMAL", requested_type: "SMS",
                    ad_compose: nil, ad_sender_name: nil, night_policy: nil)
      text(sender_id, 128, true)
      require!(%w[TRANSACTIONAL ADVERTISEMENT].include?(classification) && %w[NORMAL TEST].include?(mode) &&
               REQUEST_TYPES.include?(requested_type))
      text(body, 2000, true)
      out = { "sender_id" => sender_id }
      if recipients.nil?
        require!(e164?(recipient))
        out["recipient"] = recipient
        given = variable_set(variables)
        out["variables"] = given unless given.empty?
      else
        require!(recipient.nil? && variables.nil?)
        out["recipients"] = group(recipients)
      end
      out.merge!("classification" => classification, "mode" => mode, "requested_type" => requested_type, "body" => body)
      out["title"] = text(title, 64, false) unless title.nil?
      if asset_id.nil?
        require!(requested_type != "MMS")
      else
        visible(asset_id, 128)
        require!(%w[MMS AUTO].include?(requested_type))
        out["media"] = [{ "asset_id" => asset_id }]
      end
      advertising(out, classification, ad_compose, ad_sender_name, night_policy)
      encoded = JsonCodec.write(out)
      require!(encoded.bytesize <= 16_384)
      encoded
    end

    # The advertising request fields, refused on a TRANSACTIONAL send as the server refuses them.
    def advertising(out, classification, compose, sender_name, night_policy)
      return if compose.nil? && sender_name.nil? && night_policy.nil?

      require!(classification == "ADVERTISEMENT")
      unless compose.nil?
        require!(AD_COMPOSE_MODES.include?(compose))
        out["ad_compose"] = compose
      end
      unless sender_name.nil?
        require!(text(sender_name, 60, true).length <= 20)
        out["ad_sender_name"] = sender_name
      end
      return if night_policy.nil?

      require!(NIGHT_POLICIES.include?(night_policy))
      out["night_policy"] = night_policy
    end

    def group(recipients)
      require!(recipients.is_a?(Array) && recipients.size.between?(1, 100))
      seen = {}
      recipients.map do |entry|
        require!(entry.is_a?(Hash))
        recipient = entry[:recipient] || entry["recipient"]
        require!(e164?(recipient) && !seen.key?(recipient))
        seen[recipient] = true
        given = variable_set(entry[:variables] || entry["variables"])
        given.empty? ? { "recipient" => recipient } : { "recipient" => recipient, "variables" => given }
      end
    end

    def filter(from:, to:, status: nil, type: nil)
      require!(from.is_a?(Time) && to.is_a?(Time) && from < to && (to - from) <= 31 * 86_400)
      values = { "from" => time(from), "to" => time(to) }
      unless status.nil?
        require!(STATES.include?(status))
        values["status"] = status
      end
      unless type.nil?
        require!(CHANNELS.include?(type))
        values["type"] = type
      end
      values
    end

    def page(limit, cursor, name)
      values = {}
      values["limit"] = integer(limit, 1, 100).to_s unless limit.nil?
      values[name] = visible(cursor, name == "cursor" ? 256 : 128) unless cursor.nil?
      values
    end

    def wallet_page(limit, cursor)
      values = {}
      values["limit"] = integer(limit, 1, 100).to_s unless limit.nil?
      unless cursor.nil?
        require!(cursor.is_a?(String) && WALLET_CURSOR.match?(cursor))
        values["cursor"] = cursor
      end
      values
    end
  end
end
