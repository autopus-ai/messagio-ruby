# frozen_string_literal: true

module Msgmcp
  # Typed models for generated code: a small descriptor language, strict decoding and encoding.
  #
  # A descriptor is an array: [:s] string, [:i] integer, [:n] number, [:b] boolean, [:any]
  # opaque JSON, [:null], [:ref, name], [:arr, d], [:map, d], [:opt, d] nullable,
  # [:enum, values], [:lit, value] and [:union, members, discriminator, values]. Named object
  # types are frozen Model subclasses and named enums are string constants; both register under
  # their contract name so descriptors can refer to them before they are loaded.
  #
  # Decoding is strict about declared fields (presence, JSON type, enum membership) and keeps
  # undeclared members in #extra so a model re-encodes to exactly the JSON it came from. A
  # shape mismatch raises DecodeError("shape"); a refused input raises ValidationError.
  class Model
    TYPES = {}
    FIELD = Struct.new(:attr, :wire, :type, :required)

    class << self
      attr_reader :type_name, :fields

      # Declares the contract name and the [attribute, wire, descriptor, required] fields.
      def define(name, fields)
        @type_name = name
        @fields = fields.map { |row| FIELD.new(*row).freeze }.freeze
        attr_reader(*@fields.map { |f| f.attr.to_sym })
        TYPES[name] = self
      end

      def register_enum(name, values)
        TYPES[name] = [:enum, values]
      end

      def from_h(value)
        Codec.decode([:ref, type_name], value)
      end
    end

    attr_reader :extra

    def initialize(**values)
      names = self.class.fields.map(&:attr)
      Msgmcp.fail!(ValidationError.new) unless (values.keys.map(&:to_s) - names).empty?
      self.class.fields.each { |f| instance_variable_set(:"@#{f.attr}", values[f.attr.to_sym]) }
      @extra = {}.freeze
      @nulls = [].freeze
      freeze
    end

    def to_h
      Codec.encode([:ref, self.class.type_name], self)
    end

    def ==(other)
      other.instance_of?(self.class) && to_h == other.to_h
    end
    alias eql? ==

    def hash
      to_h.hash
    end

    def inspect
      "#<#{self.class.name} #{self.class.fields.map { |f| "#{f.attr}=#{public_send(f.attr).inspect}" }.join(' ')}>"
    end

    # Decoder hook: sets the undeclared members and the wire names that arrived as null.
    def with_wire(extra, nulls)
      copy = self.class.allocate
      instance_variables.each { |name| copy.instance_variable_set(name, instance_variable_get(name)) }
      copy.instance_variable_set(:@extra, extra.freeze)
      copy.instance_variable_set(:@nulls, nulls.freeze)
      copy.freeze
    end

    def wire_nulls
      @nulls
    end
  end

  # Descriptor-driven decode and encode for Model.
  module Codec
    module_function

    def same?(value, expected)
      value.instance_of?(expected.class) && value == expected
    end

    def scalar?(kind, value)
      case kind
      when :s then value.is_a?(String)
      when :b then [true, false].include?(value)
      when :i then value.is_a?(Integer)
      else value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)
      end
    end

    def decode(type, value)
      kind = type[0]
      case kind
      when :s, :i, :n, :b then scalar?(kind, value) ? value : shape
      when :any then value
      when :null then value.nil? ? nil : shape
      when :opt then value.nil? ? nil : decode(type[1], value)
      when :arr then value.is_a?(Array) ? value.map { |item| decode(type[1], item) } : shape
      when :map then value.is_a?(Hash) ? value.transform_values { |item| decode(type[1], item) } : shape
      when :enum then type[1].any? { |v| same?(value, v) } ? value : shape
      when :lit then same?(value, type[1]) ? value : shape
      when :union then decode_union(type, value)
      else
        target = Model::TYPES.fetch(type[1])
        target.is_a?(Array) ? decode(target, value) : decode_object(target, value)
      end
    end

    def decode_union(type, value)
      _, members, disc, values = type
      if disc && value.is_a?(Hash)
        members.zip(values).each { |member, tag| return decode(member, value) if same?(value[disc], tag) }
      end
      members.each do |member|
        return decode(member, value)
      rescue DecodeError
        next
      end
      shape
    end

    def decode_object(cls, value)
      shape unless value.is_a?(Hash)
      values = {}
      nulls = []
      cls.fields.each do |f|
        unless value.key?(f.wire)
          shape if f.required
          next
        end
        values[f.attr.to_sym] = decode(f.type, value[f.wire])
        nulls << f.wire if value[f.wire].nil?
      end
      known = cls.fields.map(&:wire)
      cls.new(**values).with_wire(value.reject { |key, _| known.include?(key) }, nulls)
    end

    def shape
      Msgmcp.fail!(DecodeError.new("shape"))
    end

    # The JSON value of value under descriptor type: a Model or a plain JSON value.
    def encode(type, value)
      kind = type[0]
      case kind
      when :s, :i, :n, :b then scalar?(kind, value) ? value : refuse
      when :any then plain(value)
      when :null then value.nil? ? nil : refuse
      when :opt then value.nil? ? nil : encode(type[1], value)
      when :arr then value.is_a?(Array) ? value.map { |item| encode(type[1], item) } : refuse
      when :map then encode_map(type, value)
      when :enum then type[1].any? { |v| same?(value, v) } ? value : refuse
      when :lit then same?(value, type[1]) ? value : refuse
      when :union then encode_union(type, value)
      else
        target = Model::TYPES.fetch(type[1])
        target.is_a?(Array) ? encode(target, value) : encode_object(target, value)
      end
    end

    def encode_map(type, value)
      refuse unless value.is_a?(Hash) && value.keys.all? { |key| key.is_a?(String) }
      value.transform_values { |item| encode(type[1], item) }
    end

    def encode_union(type, value)
      type[1].each do |member|
        return encode(member, value)
      rescue ValidationError
        next
      end
      refuse
    end

    def encode_object(cls, value)
      return encode_hash(cls, value) if value.is_a?(Hash)

      refuse unless value.instance_of?(cls)
      out = {}
      cls.fields.each do |f|
        item = value.public_send(f.attr)
        if !item.nil? then out[f.wire] = encode(f.type, item)
        elsif f.required || value.wire_nulls.include?(f.wire) then out[f.wire] = encode(f.type, nil)
        end
      end
      value.extra.each { |key, item| out[key] = item unless out.key?(key) }
      out
    end

    def encode_hash(cls, value)
      refuse unless value.keys.all? { |key| key.is_a?(String) }
      out = value.transform_values { |item| plain(item) }
      cls.fields.each do |f|
        if out.key?(f.wire) then out[f.wire] = encode(f.type, out[f.wire])
        elsif f.required then refuse
        end
      end
      out
    end

    def plain(value)
      case value
      when Model then value.to_h
      when Array then value.map { |item| plain(item) }
      when Hash then value.transform_values { |item| plain(item) }
      else value
      end
    end

    def refuse
      Msgmcp.fail!(ValidationError.new)
    end
  end
end
