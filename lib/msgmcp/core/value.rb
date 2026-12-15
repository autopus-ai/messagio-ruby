# frozen_string_literal: true

module Msgmcp
  # The immutable value type every answer uses: a keyword Struct frozen on construction.
  module Models
    def self.value(*fields)
      Struct.new(*fields, keyword_init: true) do
        def initialize(**)
          super
          freeze
        end
      end
    end
  end
end
