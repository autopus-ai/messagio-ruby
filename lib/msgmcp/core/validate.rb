# frozen_string_literal: true

require "erb"

module Msgmcp
  # Shared request checks every operation uses: visible tokens, path segments, UTF-8 bounds,
  # RFC 3339 instants and query encoding. A refused input raises ValidationError before anything
  # is sent. This module belongs to the hand-written core; generated operations call it.
  module Validate
    VISIBLE = /\A[!-~]+\z/.freeze
    E164 = /\A\+[1-9][0-9]{7,14}\z/.freeze
    HELPERS = %i[require! visible integer encode segment e164? text time query].freeze

    module_function

    def require!(valid)
      Msgmcp.fail!(ValidationError.new) unless valid
    end

    def visible(value, maximum)
      require!(value.is_a?(String) && value.length <= maximum && VISIBLE.match?(value))
      value
    end

    def integer(value, low, high)
      require!(value.is_a?(Integer) && value.between?(low, high))
      value
    end

    def encode(value)
      ERB::Util.url_encode(value)
    end

    # One path segment. Separators, dot segments and escapes are refused, then it is encoded.
    def segment(value)
      visible(value, 128)
      require!(![".", ".."].include?(value) && !value.match?(%r{[\\/?#%]}))
      encode(value)
    end

    def e164?(value)
      value.is_a?(String) && E164.match?(value)
    end

    def text(value, maximum, required)
      require!(!JsonCodec.utf8(value).nil? && (!required || !value.empty?) && value.bytesize <= maximum)
      value
    end

    # An RFC 3339 UTC instant with trailing fractional zeros removed, as the server echoes it.
    def time(value)
      require!(value.is_a?(Time))
      at = value.getutc
      require!(at.year > 1 && at.year <= 9999)
      micro = at.usec
      fraction = micro.zero? ? "" : ".#{format('%06d', micro).sub(/0+\z/, '')}"
      at.strftime("%Y-%m-%dT%H:%M:%S") + fraction + "Z"
    end

    def query(values)
      return "" if values.empty?

      "?" + values.map { |key, value| "#{encode(key)}=#{encode(value)}" }.join("&")
    end
  end
end
