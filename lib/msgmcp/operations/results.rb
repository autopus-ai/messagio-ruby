# frozen_string_literal: true

require "time"

module Msgmcp
  # Projections of declared answers. Anything outside the declared shape is a ProtocolError.
  module Results
    IDENT = /\A[!-~]{1,128}\z/.freeze
    MASK = /\A\*{8}[0-9]{4}\z/.freeze
    WALLET_CURSOR = /\A[A-Za-z0-9_-]{1,512}\z/.freeze
    INSTANT = /\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?Z\z/.freeze
    # The contract's compliance_warning enum in answer order (contracts/v1 message-composition).
    WARNING_CODES = %w[ad_prefix_missing ad_optout_missing ad_sender_missing ad_night_window
                       ad_label_changed_type ad_night_deferred looks_like_advertisement].freeze
    # A send answer adds the night reservation's scheduled state to the read states.
    ACCEPT_STATES = (["scheduled"] + Inputs::STATES).freeze

    module_function

    def protocol!(valid)
      Msgmcp.fail!(ProtocolError.new) unless valid
    end

    def obj(value)
      protocol!(value.is_a?(Hash))
      value
    end

    def string(row, key)
      value = row[key]
      protocol!(value.is_a?(String))
      value
    end

    def number(row, key, signed: false)
      value = row[key]
      protocol!(value.is_a?(Integer) && (signed || value >= 0))
      value
    end

    # A lenient RFC 3339 UTC instant.
    def instant(value)
      protocol!(value.is_a?(String) && INSTANT.match?(value))
      Time.iso8601(value).utc
    rescue ArgumentError
      Msgmcp.fail!(ProtocolError.new)
    end

    # An instant that must be written exactly as the canonical form of itself.
    def timestamp(value)
      at = instant(value)
      protocol!(Inputs.time(at) == value)
      at
    end

    def resolved_type(row)
      value = string(row, "resolved_type")
      protocol!(Inputs::CHANNELS.include?(value))
      value
    end

    def status(row, states = Inputs::STATES)
      state = string(row, "state")
      mode = string(row, "mode")
      ident = string(row, "message_id")
      protocol!(states.include?(state) && %w[NORMAL TEST].include?(mode) && IDENT.match?(ident) &&
                MASK.match?(string(row, "recipient_mask")))
      MessageStatus.new(message_id: ident, state: state, resolved_type: resolved_type(row), mode: mode,
                        title_bytes: number(row, "title_bytes"), body_bytes: number(row, "body_bytes"),
                        media_count: number(row, "media_count"), recipient_mask: row["recipient_mask"])
    end

    def message(row)
      row = obj(row)
      protocol!([true, false].include?(row["replayed"]))
      one = status(row, ACCEPT_STATES)
      deferred = deferral(row)
      protocol!(deferred.nil? || one.state == "scheduled")
      Message.new(**one.to_h, replayed: row["replayed"], deferral: deferred, compliance_warnings: warnings(row),
                  advertising: advertising(row), price: price(row))
    end

    # GET /v1/messages/{id}: the message status a read carries; a read is never a replay.
    def detail(row)
      Message.new(**status(obj(row)).to_h, replayed: false, compliance_warnings: [].freeze)
    end

    def group(row)
      row = obj(row)
      rows = row["statuses"]
      protocol!([true, false].include?(row["replayed"]) && rows.is_a?(Array) &&
                rows.size.between?(1, 100))
      statuses = rows.map { |one| group_status(obj(one)) }
      MessageGroup.new(replayed: row["replayed"], statuses: statuses.freeze, deferral: deferral(row),
                       compliance_warnings: warnings(row))
    end

    def group_status(row)
      return status(row, ACCEPT_STATES) unless row["state"] == "excluded"

      protocol!(MASK.match?(string(row, "recipient_mask")))
      MessageStatus.new(state: "excluded", recipient_mask: row["recipient_mask"])
    end

    def preview(row)
      row = obj(row)
      Preview.new(resolved_type: resolved_type(row), title: string(row, "title"), body: string(row, "body"),
                  title_bytes: number(row, "title_bytes"), body_bytes: number(row, "body_bytes"),
                  media_count: number(row, "media_count"), composition_digest: string(row, "composition_digest"),
                  compliance_warnings: warnings(row), ad_keywords: ad_keywords(row),
                  advertising: advertising(row), price: price(row))
    end

    def media(row)
      row = obj(row)
      ident = string(row, "asset_id")
      size = number(row, "byte_count")
      protocol!(IDENT.match?(ident) && size.between?(1, 200_000) &&
                string(row, "mime_type") == "image/jpeg")
      MediaAsset.new(asset_id: ident, mime_type: "image/jpeg", byte_count: size)
    end

    def money(value, signed: false)
      row = obj(value)
      protocol!(string(row, "currency") == "KRW" && number(row, "scale") == 2)
      Money.new(currency: "KRW", scale: 2, amount_minor: number(row, "amount_minor", signed: signed))
    end

    def wallet(row)
      row = obj(row)
      posted = money(row["posted"])
      held = money(row["held"])
      available = money(row["available"])
      protocol!(posted.amount_minor - held.amount_minor == available.amount_minor)
      WalletBalance.new(posted: posted, held: held, available: available)
    end

    # A quote bound to its request: product, quantity, exact total, and 201/fresh or 200/replayed.
    def quote(status_code, row, product, quantity)
      row = obj(row)
      ident = string(row, "quote_id")
      unit = money(row["unit"])
      total = money(row["total"])
      replayed = row["replayed"]
      protocol!(IDENT.match?(ident) && string(row, "product_code") == product && number(row, "quantity") == quantity &&
                unit.amount_minor.positive? && total.amount_minor.positive? && [true, false].include?(replayed) &&
                unit.amount_minor * quantity == total.amount_minor &&
                ((status_code == 201 && !replayed) || (status_code == 200 && replayed)))
      Quote.new(quote_id: ident, product_code: product, quantity: quantity, unit: unit, total: total,
                expires_at: timestamp(row["expires_at"]), replayed: replayed)
    end

    def wallet_entries(row, limit)
      row = obj(row)
      rows = row["entries"]
      protocol!(rows.is_a?(Array) && rows.size <= (limit || 50))
      cursor = nil
      if row.key?("next_cursor")
        cursor = string(row, "next_cursor")
        protocol!(WALLET_CURSOR.match?(cursor))
      end
      entries = rows.map do |item|
        item = obj(item)
        protocol!(!string(item, "entry_id").empty?)
        WalletEntry.new(entry_id: item["entry_id"], delta: money(item["delta"], signed: true),
                        created_at: timestamp(item["created_at"]))
      end
      WalletEntriesPage.new(entries: entries.freeze, next_cursor: cursor)
    end
  end
end
