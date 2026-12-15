# frozen_string_literal: true

module Msgmcp
  # The server's clock rule and the greedy batch cutting, as the shared vectors define them.
  module CrmBatch
    module_function

    def format_instant(time)
      time.getutc.strftime("%Y-%m-%dT%H:%M:%S.%LZ")
    end

    def millis(value)
      at = CrmValidation.parse_instant(value)
      (at.to_i * 1000) + (at.nsec / 1_000_000)
    end

    def from_millis(value)
      format_instant(Time.at(value / 1000, (value % 1000) * 1000, :usec).utc)
    end

    # The skew correction and time window for one item timestamp.
    def adjust_clock(received_at:, sent_at:, timestamp:)
      received = millis(received_at)
      occurred = millis(timestamp)
      adjusted = false
      if sent_at
        offset = received - millis(sent_at)
        if offset.abs > 60_000
          occurred += offset
          adjusted = true
        end
      end
      return { outcome: "too_old", timestamp: nil, clock_adjusted: adjusted } if occurred < received - 2_592_000_000
      return { outcome: "clamped", timestamp: from_millis(received), clock_adjusted: true } if occurred > received + 600_000

      { outcome: "accepted", timestamp: from_millis(occurred), clock_adjusted: adjusted }
    end

    # Greedy in-order cutting: overhead plus every item plus one comma after the first.
    def split(sizes, max_items:, max_bytes:, overhead:)
      chunks = []
      oversize = []
      current = []
      used = overhead
      sizes.each_with_index do |size, index|
        if overhead + size > max_bytes
          oversize << index
          next
        end
        if current.size == max_items || used + (current.empty? ? size : size + 1) > max_bytes
          chunks << current
          current = []
          used = overhead
        end
        used += current.empty? ? size : size + 1
        current << index
      end
      chunks << current unless current.empty?
      { chunks: chunks, oversize: oversize }
    end
  end
end
