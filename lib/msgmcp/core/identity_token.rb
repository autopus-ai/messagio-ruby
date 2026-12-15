# frozen_string_literal: true

require "openssl"

module Msgmcp
  # Identity tokens a device presents with a publishable ingest key. The customer's backend
  # signs with the workspace identity secret; the device holds only the token. The format is
  # the contract's identity_token: a compact HS256 JWS whose header is exactly {"alg","kid"} and
  # whose claims are exactly {"wid","sub","iat","exp"}, in that order, without whitespace, so
  # every SDK emits byte-identical tokens for the same input.
  module IdentityToken
    MAX_TTL = 604_800
    SECRET = /\Amsk_id_[A-Za-z0-9_-]{43}\z/.freeze
    KID = /\Aik_[0-9a-f]{16}\z/.freeze
    WORKSPACE = /\A[!-~]{1,128}\z/.freeze

    module_function

    # ttl is whole seconds from 1 to 604800. The HMAC key is the UTF-8 bytes of the whole secret,
    # prefix included. The secret never appears in an error.
    def sign(external_id:, workspace_id:, ttl:, secret:, kid:, issued_at: nil)
      Validate.require!(secret.is_a?(String) && SECRET.match?(secret))
      Validate.require!(kid.is_a?(String) && KID.match?(kid))
      Validate.require!(CrmValidation.matches?(CrmValidation::USER_ID, external_id))
      Validate.require!(workspace_id.is_a?(String) && WORKSPACE.match?(workspace_id))
      Validate.require!(ttl.is_a?(Integer) && ttl.between?(1, MAX_TTL))
      iat = issued(issued_at)
      Validate.require!(iat >= 0 && iat < (2**53) - ttl)
      header = segment(JsonCodec.write("alg" => "HS256", "kid" => kid))
      claims = segment(JsonCodec.write("wid" => workspace_id, "sub" => external_id, "iat" => iat, "exp" => iat + ttl))
      signing = "#{header}.#{claims}"
      "#{signing}.#{segment(OpenSSL::HMAC.digest('SHA256', secret.b, signing))}"
    end

    def issued(value)
      return Time.now.to_i if value.nil?
      return value.to_i if value.is_a?(Time)

      Validate.require!(value.is_a?(Integer))
      value
    end

    def segment(raw)
      [raw].pack("m0").tr("+/", "-_").delete("=")
    end
  end
end
