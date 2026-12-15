# frozen_string_literal: true

require_relative "lib/msgmcp/core/version"

Gem::Specification.new do |spec|
  spec.name = "messagio"
  spec.version = Msgmcp::VERSION
  spec.summary = "Messagio server SDK: API-key client, CRM ingest, identity tokens and webhook verification"
  spec.authors = ["Messagio Inc."]
  spec.license = "Apache-2.0"
  spec.files = Dir["lib/**/*.rb"] + ["README.md", "CHANGELOG.md", "LICENSE", "NOTICE"]
  spec.require_paths = ["lib"]
  spec.required_ruby_version = ">= 3.1"
  spec.homepage = "https://messag.io"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["source_code_uri"] = "https://github.com/autopus-ai/messagio-ruby"
  spec.metadata["changelog_uri"] = "https://github.com/autopus-ai/messagio-ruby/blob/main/CHANGELOG.md"
  spec.metadata["rubygems_mfa_required"] = "true"
end
