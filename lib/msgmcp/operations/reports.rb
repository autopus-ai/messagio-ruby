# frozen_string_literal: true

require "date"

module Msgmcp
  # Pages, sender and suppression rows, and the reconciled reporting reads.
  module Reports
    R = Results
    private_constant :R

    VISIBLE = /\A[!-~]+\z/.freeze
    SUPPRESSION_MASK = /\A\+\*{2,11}[0-9]{4}\z/.freeze
    REGISTRATION = %w[pending approved rejected].freeze
    REVIEW = %w[pending in_review approved rejected].freeze
    EFFECTIVE = (REVIEW + ["blocked"]).freeze
    OPERATIONS = %w[created assigned approved rejected blocked unblocked].freeze
    REASONS = %w[identity_unverified ownership_unverified policy_risk risk_hold security_hold operator_hold
                 issue_resolved false_positive].freeze

    module_function

    def sender(row)
      row = R.obj(row)
      value = Sender.new(sender_id: R.string(row, "sender_id"), sender_mask: R.string(row, "sender_mask"),
                         registration_status: R.string(row, "registration_status"),
                         registration_version: R.number(row, "registration_version"),
                         review_state: R.string(row, "review_state"), policy_version: R.number(row, "policy_version"),
                         effective_state: R.string(row, "effective_state"))
      R.protocol!(!value.sender_id.empty? && Results::MASK.match?(value.sender_mask) &&
                  REGISTRATION.include?(value.registration_status) && value.registration_version.positive? &&
                  REVIEW.include?(value.review_state) && value.policy_version.positive? &&
                  EFFECTIVE.include?(value.effective_state))
      value
    end

    def sender_history(row, limit)
      row = R.obj(row)
      rows = row["events"]
      R.protocol!(rows.is_a?(Array) && rows.size <= (limit || 50))
      cursor = row.key?("next_cursor") ? R.string(row, "next_cursor") : nil
      R.protocol!(cursor.nil? || (cursor.length <= 256 && VISIBLE.match?(cursor)))
      events = rows.map { |item| history_entry(R.obj(item)) }
      SenderHistoryPage.new(events: events.freeze, next_cursor: cursor)
    end

    def history_entry(item)
      reason = item.key?("reason") ? R.string(item, "reason") : nil
      entry = SenderHistoryEntry.new(policy_version: R.number(item, "policy_version"),
                                     operation: R.string(item, "operation"), reason: reason,
                                     registration_status: R.string(item, "registration_status"),
                                     review_state: R.string(item, "review_state"),
                                     effective_state: R.string(item, "effective_state"))
      R.protocol!(entry.policy_version.positive? && OPERATIONS.include?(entry.operation) &&
                  (reason.nil? || REASONS.include?(reason)) && REGISTRATION.include?(entry.registration_status) &&
                  REVIEW.include?(entry.review_state) && EFFECTIVE.include?(entry.effective_state))
      entry
    end

    def suppression(row)
      row = R.obj(row)
      value = Suppression.new(suppression_id: R.string(row, "suppression_id"), sender_id: R.string(row, "sender_id"),
                              recipient_mask: R.string(row, "recipient_mask"), source: R.string(row, "source"),
                              state: R.string(row, "state"), version: R.number(row, "version"))
      R.protocol!(!value.suppression_id.empty? && !value.sender_id.empty? &&
                  SUPPRESSION_MASK.match?(value.recipient_mask) &&
                  %w[customer provider_opt_out].include?(value.source) && %w[ACTIVE RELEASED].include?(value.state) &&
                  value.version.positive?)
      value
    end

    # A bounded page whose message cursor must name its last row (compound key when recent).
    def page(row, rows_key, cursor_key, recent: false)
      row = R.obj(row)
      rows = row[rows_key]
      R.protocol!(rows.is_a?(Array) && rows.size <= 100)
      cursor = row[cursor_key]
      limit = cursor_key == "next_after_id" ? 128 : 256
      R.protocol!(cursor.nil? || (cursor.is_a?(String) && cursor.length <= limit && VISIBLE.match?(cursor)))
      items = rows.map { |item| R.obj(item) }
      seen = {}
      items.each do |item|
        case rows_key
        when "messages" then message_row(item)
        when "senders" then sender(item)
        else
          ident = suppression(item).suppression_id
          R.protocol!(!seen.key?(ident))
          seen[ident] = true
        end
      end
      check_cursor(items, cursor, recent) if rows_key == "messages" && cursor
      Page.new(items: items.freeze, next_cursor: cursor)
    end

    def message_row(item)
      R.message(item.reject { |key, _| key == "created_at" }.merge("replayed" => false))
      R.protocol!(item["title_bytes"] <= 64 && item["body_bytes"].between?(1, 2000) && item["media_count"] <= 1)
      R.timestamp(item["created_at"])
    end

    def check_cursor(items, cursor, recent)
      R.protocol!(!items.empty?)
      expected = items.last["message_id"]
      if recent
        at = R.timestamp(items.last["created_at"])
        expected = "#{(at.to_i * 1_000_000) + at.usec}:#{expected}"
      end
      R.protocol!(cursor == expected)
    end

    def states(counts)
      counts = R.obj(counts)
      Inputs::STATES.sum { |state| R.number(counts, state) }
    end

    # Every channel's states add up to its total, and the channels to the whole.
    def channels(value, total)
      breakdown = R.obj(value)
      accounted = breakdown.values.sum do |slice|
        slice = R.obj(slice)
        inner = states(slice["state_counts"])
        R.protocol!(inner == R.number(slice, "total"))
        inner
      end
      R.protocol!(accounted == total)
    end

    def summary(row, from, to)
      row = R.obj(row)
      R.protocol!(row["from"] == from && row["to"] == to)
      total = states(row["state_counts"])
      R.protocol!(total == R.number(row, "total"))
      channels(row["channels"], total)
      row
    end

    def metrics(row, months)
      row = R.obj(row)
      R.protocol!(row["months"].is_a?(Array) && row["months"].size == months)
      R.timestamp(row["from"])
      R.timestamp(row["to"])
      previous = ""
      total = row["months"].sum do |month|
        month = R.obj(month)
        label = R.string(month, "month")
        R.protocol!(!label.empty? && label > previous)
        previous = label
        inner = states(month["state_counts"])
        R.protocol!(inner == R.number(month, "total"))
        channels(month["channels"], inner)
        inner
      end
      R.protocol!(total == R.number(row, "total"))
      row
    end
  end
end
