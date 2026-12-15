# frozen_string_literal: true

require "json"

module Msgmcp
  # Raises an SDK error without chaining the exception being handled, so a rescued library
  # error (which may quote request data) never rides along as #cause.
  def self.fail!(error)
    raise error, cause: nil
  end

  # Strict JSON reading and the compact writer every SDK agrees on byte for byte.
  module JsonCodec
    INT64 = 2**63
    # json 2.13 builds objects natively and takes an explicit duplicate-member option instead.
    DUPLICATE_OPTION = Gem::Version.new(JSON::VERSION) >= Gem::Version.new("2.13")

    # Rejects a repeated member on json versions that build objects through #[]=.
    class StrictHash < Hash
      def []=(key, value)
        raise JSON::ParserError, "duplicate member" if key?(key)

        super
      end
    end

    module_function

    # Parses UTF-8 JSON, refusing duplicate members, NaN, invalid UTF-8, lone surrogates,
    # integers outside int64 and (unless fractions) fractions and exponents. The depth and
    # token caps are checked on the text before it is parsed.
    def parse(raw, fractions: false, max_depth: 32, max_tokens: nil)
      text = raw.dup.force_encoding(Encoding::UTF_8)
      Msgmcp.fail!(DecodeError.new) unless text.valid_encoding?
      depth, tokens = measure(text)
      Msgmcp.fail!(DecodeError.new("depth_exceeded")) if depth > max_depth
      Msgmcp.fail!(DecodeError.new("token_limit")) if max_tokens && tokens > max_tokens
      options = { object_class: StrictHash, max_nesting: max_depth + 1, allow_nan: false, create_additions: false }
      options[:allow_duplicate_key] = false if DUPLICATE_OPTION
      value = JSON.parse(text, options)
      check(value, fractions)
      plain(value)
    rescue JSON::ParserError => e
      Msgmcp.fail!(DecodeError.new(e.message.match?(/duplicate/i) ? "duplicate_key" : "invalid_json"))
    rescue EncodingError, ArgumentError
      Msgmcp.fail!(DecodeError.new)
    end

    # [nesting depth, value tokens] of JSON text: every object and array is one level; every
    # container and every scalar is one token.
    def measure(text)
      depth = deepest = tokens = 0
      in_string = escaped = scalar = false
      text.each_char do |char|
        if in_string
          if escaped then escaped = false
          elsif char == "\\" then escaped = true
          elsif char == '"' then in_string = false
          end
          next
        end
        case char
        when "{", "["
          depth += 1
          deepest = depth if depth > deepest
          tokens += 1
          scalar = false
        when "}", "]", ",", ":", " ", "\t", "\r", "\n"
          depth -= 1 if ["}", "]"].include?(char)
          scalar = false
        when '"'
          in_string = true
          tokens += 1
        else
          tokens += 1 unless scalar
          scalar = true
        end
      end
      [deepest, tokens]
    end

    def check(value, fractions = false)
      case value
      when Float then Msgmcp.fail!(DecodeError.new) unless fractions && value.finite?
      when Integer then Msgmcp.fail!(DecodeError.new) unless value >= -INT64 && value < INT64
      when String then Msgmcp.fail!(DecodeError.new) unless value.valid_encoding?
      when Array then value.each { |item| check(item, fractions) }
      when Hash then value.each { |key, item| check(key) || check(item, fractions) }
      end
      nil
    end

    def plain(value)
      case value
      when Hash then value.each_with_object({}) { |(key, item), out| out[key] = plain(item) }
      when Array then value.map { |item| plain(item) }
      else value
      end
    end

    # The value as valid UTF-8 text, or nil. ASCII-only text in another encoding (a Symbol's
    # name, SecureRandom output) is the same bytes and is accepted.
    def utf8(value)
      return nil unless value.is_a?(String) && value.valid_encoding?
      return value if value.encoding == Encoding::UTF_8
      return nil unless value.ascii_only?

      value.dup.force_encoding(Encoding::UTF_8)
    end

    def finite_number?(value)
      value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
    end

    # JavaScript prints an integral double without a fraction; match it so byte counts and
    # identity-token segments are identical across SDKs.
    def normalise(value)
      case value
      when nil, true, false, Integer then value
      when String
        utf8(value) || Msgmcp.fail!(ValidationError.new)
      when Symbol then normalise(value.to_s)
      when Float
        Msgmcp.fail!(ValidationError.new) unless value.finite?
        value == value.to_i && value.abs < 1e15 ? value.to_i : value
      when Array then value.map { |item| normalise(item) }
      when Hash
        value.each_with_object({}) do |(key, item), out|
          Msgmcp.fail!(ValidationError.new) unless key.is_a?(String) || key.is_a?(Symbol)
          out[normalise(key.to_s)] = normalise(item)
        end
      else Msgmcp.fail!(ValidationError.new)
      end
    end

    # Compact JSON in JavaScript's JSON.stringify form (no whitespace, raw non-ASCII).
    def write(value)
      JSON.generate(normalise(value), script_safe: false, ascii_only: false)
    rescue JSON::GeneratorError, EncodingError
      Msgmcp.fail!(ValidationError.new)
    end

    # write for a request body, refusing object keys that collide case-insensitively.
    def canonical(value)
      distinct(value)
      write(value)
    end

    def distinct(value)
      case value
      when Hash
        Msgmcp.fail!(ValidationError.new) unless value.keys.map { |key| key.to_s.downcase }.uniq.size == value.size
        value.each_value { |item| distinct(item) }
      when Array then value.each { |item| distinct(item) }
      end
    end
  end
end
