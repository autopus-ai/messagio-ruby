# frozen_string_literal: true

module Msgmcp
  # The bounded day/sender aggregate and the current pricing read.
  module Aggregates
    R = Results
    private_constant :R
    MAX_BUCKETS = 200
    SEOUL = "+09:00"

    module_function

    # Every Korean calendar day the half-open window touches, in calendar order.
    def day_keys(from, to)
      day = from.getlocal(SEOUL).to_date
      last = (to - Rational(1, 1_000_000)).getlocal(SEOUL).to_date
      keys = []
      while day <= last
        keys << day.iso8601
        R.protocol!(keys.size <= MAX_BUCKETS)
        day += 1
      end
      keys
    end

    def aggregate(row, dimension, from, to)
      row = R.obj(row)
      R.protocol!(row["dimension"] == dimension)
      R.protocol!(R.timestamp(row["from"]) == from && R.timestamp(row["to"]) == to)
      buckets = row["buckets"]
      R.protocol!(buckets.is_a?(Array) && buckets.size <= MAX_BUCKETS)
      keys = []
      total = buckets.sum do |bucket|
        bucket = R.obj(bucket)
        key = R.string(bucket, "key")
        R.protocol!(Results::IDENT.match?(key))
        keys << key
        declared = R.number(bucket, "total")
        R.protocol!(Reports.states(bucket["state_counts"]) == declared)
        Reports.channels(bucket["channels"], declared)
        declared
      end
      R.protocol!(total == R.number(row, "total"))
      R.protocol!(dimension == "day" ? keys == day_keys(from, to) : keys.uniq.size == keys.size)
      row
    end

    def pricing(row)
      row = R.obj(row)
      now = R.instant(row["as_of"])
      rates = row["rates"]
      R.protocol!(rates.is_a?(Array) && rates.size.between?(2, 3))
      products = rates.map do |rate|
        rate = R.obj(rate)
        code = R.string(rate, "product_code")
        R.protocol!(%w[message.sms message.lms message.mms].include?(code) &&
                    %w[GLOBAL WORKSPACE].include?(R.string(rate, "scope")) && !R.string(rate, "rate_id").empty? &&
                    !R.string(rate, "version_id").empty? && R.money(rate["unit"]).amount_minor.positive? &&
                    now >= R.instant(rate["effective_from"]))
        R.protocol!(now < R.instant(rate["effective_until"])) unless rate["effective_until"].nil?
        code
      end
      R.protocol!(products.uniq.size == products.size && (%w[message.sms message.lms] - products).empty?)
      row
    end
  end
end
