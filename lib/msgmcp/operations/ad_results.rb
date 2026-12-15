# frozen_string_literal: true

module Msgmcp
  # Projections of the advertising answer members (ad-optout contract section 3). An absent
  # member projects to nil, or to an empty list for the list members.
  module Results
    OPT_OUT_NUMBER = /\A080[0-9]{5,10}\z/.freeze
    LABEL_FIXES = %w[exact leading_space_removed lookalike_replaced inserted].freeze
    SEND_TYPES = %w[SMS LMS MMS].freeze

    module_function

    # An optional compliance_warnings member: 1-7 distinct known codes.
    def warnings(row)
      return [].freeze unless row.key?("compliance_warnings")

      rows = row["compliance_warnings"]
      protocol!(rows.is_a?(Array) && rows.size.between?(1, WARNING_CODES.size))
      seen = {}
      rows.map do |item|
        item = obj(item)
        code = string(item, "code")
        protocol!(WARNING_CODES.include?(code) && !seen.key?(code) &&
                  %w[ADVISORY ENFORCED].include?(string(item, "severity")))
        seen[code] = true
        ComplianceWarning.new(code: code, severity: item["severity"])
      end.freeze
    end

    def optional_string(row, key)
      row.key?(key) ? string(row, key) : nil
    end

    def optional_number(row, key)
      row.key?(key) ? number(row, key) : nil
    end

    def send_type(row, key, optional: false)
      return nil if optional && !row.key?(key)

      value = string(row, key)
      protocol!(SEND_TYPES.include?(value))
      value
    end

    def flag(row, key)
      protocol!([true, false].include?(row[key]))
      row[key]
    end

    def advertising(row)
      return nil unless row.key?("advertising")

      a = obj(row["advertising"])
      ad = AdvertisingComposition.new(
        applied: flag(a, "applied"), compose: optional_string(a, "compose"), sender_name: optional_string(a, "sender_name"),
        opt_out_number: optional_string(a, "opt_out_number"), title_label_fix: string(a, "title_label_fix"),
        label_fix: optional_string(a, "label_fix"), sender_inserted: flag(a, "sender_inserted"),
        footer_appended: flag(a, "footer_appended"), rendered_prefix: string(a, "rendered_prefix"),
        rendered_suffix: string(a, "rendered_suffix"), added_bytes: number(a, "added_bytes", signed: true),
        type_before: send_type(a, "type_before", optional: true), type_after: send_type(a, "type_after", optional: true)
      )
      protocol!((ad.compose.nil? || Inputs::AD_COMPOSE_MODES.include?(ad.compose)) &&
                (ad.label_fix.nil? || LABEL_FIXES.include?(ad.label_fix)) &&
                (ad.title_label_fix.empty? || LABEL_FIXES.include?(ad.title_label_fix)) &&
                (ad.sender_name.nil? || ad.sender_name.length.between?(1, 20)) &&
                (ad.opt_out_number.nil? || OPT_OUT_NUMBER.match?(ad.opt_out_number)))
      ad
    end

    def price(row)
      return nil unless row.key?("price")

      p = obj(row["price"])
      before = nil
      if p.key?("before")
        b = obj(p["before"])
        before = PriceBefore.new(resolved_type: send_type(b, "resolved_type"), unit_minor: optional_number(b, "unit_minor"))
      end
      MessagePrice.new(resolved_type: send_type(p, "resolved_type"), unit_minor: optional_number(p, "unit_minor"),
                       cost_minor: optional_number(p, "cost_minor"), before: before)
    end

    # The night deferral members, which come together or not at all.
    def deferral(row)
      return nil unless %w[status scheduled_at deferred_from].any? { |key| row.key?(key) }

      protocol!(string(row, "status") == "SCHEDULED")
      Deferral.new(status: "SCHEDULED", scheduled_at: instant(row["scheduled_at"]),
                   deferred_from: instant(row["deferred_from"]))
    end

    # An optional ad_keywords list: 1-32 words of 1-32 characters.
    def ad_keywords(row)
      return [].freeze unless row.key?("ad_keywords")

      words = row["ad_keywords"]
      protocol!(words.is_a?(Array) && words.size.between?(1, 32) &&
                words.all? { |word| word.is_a?(String) && word.length.between?(1, 32) })
      words.dup.freeze
    end
  end
end
