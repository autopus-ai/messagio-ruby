# frozen_string_literal: true

# msgmcp server SDK for Ruby: API-key client, CRM ingest, identity tokens and webhook checks.
#
# msgmcp/core is the hand-written runtime (transport, origins, errors, strict JSON, request
# checks, webhook verification, CRM ingest, identity tokens) and never depends on
# msgmcp/operations, which holds the per-operation methods and models that contract-generated
# code can replace without touching the core.
require_relative "msgmcp/core/version"
require_relative "msgmcp/generated/defaults"
require_relative "msgmcp/core/errors"
require_relative "msgmcp/core/json_codec"
require_relative "msgmcp/core/value"
require_relative "msgmcp/core/validate"
require_relative "msgmcp/core/transport"
require_relative "msgmcp/core/model"
require_relative "msgmcp/core/idempotency"
require_relative "msgmcp/core/retry"
require_relative "msgmcp/core/operation"
require_relative "msgmcp/core/webhook"
require_relative "msgmcp/core/crm_validation"
require_relative "msgmcp/core/crm_batch"
require_relative "msgmcp/core/crm_transport"
require_relative "msgmcp/core/crm"
require_relative "msgmcp/core/identity_token"
require_relative "msgmcp/generated/all"
require_relative "msgmcp/operations/models"
require_relative "msgmcp/operations/inputs"
require_relative "msgmcp/operations/results"
require_relative "msgmcp/operations/ad_results"
require_relative "msgmcp/operations/reports"
require_relative "msgmcp/operations/aggregates"
require_relative "msgmcp/operations/exports"
require_relative "msgmcp/operations/client"
