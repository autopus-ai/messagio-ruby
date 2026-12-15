# frozen_string_literal: true

require "securerandom"

module Msgmcp
  # Synchronous API-key client for the public customer API and the P5 message API: hand-written
  # conveniences over the generated operations. Each method checks its inputs, sends through the
  # generated Operation of the same contract operation (route, authority, idempotency, bounds,
  # refusal mapping) on Msgmcp::ApiClient and projects the answer.
  #
  # Safe calls retry under the contract's rule (max_retries: 0 turns that off); after an ambiguous
  # failure, reconcile with the same persisted idempotency key. delivery_unknown is a message state, not a retry signal. Public and P5 origins are
  # separate and explicit; inputs cannot change either authority.
  class Client
    API_KEY = /\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z/.freeze
    I = Inputs
    private_constant :I

    def initialize(public_base_url:, p5_base_url:, api_key:, timeout: Defaults::TIMEOUT, max_retries: Retry::DEFAULT_MAX_RETRIES,
                   total_timeout: Retry::DEFAULT_TOTAL_TIMEOUT, clock: nil)
      @public = Transport.origin(public_base_url)
      @p5 = Transport.origin(p5_base_url)
      I.require!(api_key.is_a?(String) && api_key.length <= 249 && API_KEY.match?(api_key))
      @key = api_key
      @http = Transport.new(api_key, timeout: timeout)
      @api = ApiClient.new(public_origin: @public, p5_origin: @p5, api_key: api_key, timeout: timeout,
                           max_retries: max_retries, total_timeout: total_timeout, clock: clock)
    end

    def inspect
      "#<Msgmcp::Client credentials=redacted>"
    end

    # POST /v1/messages to one recipient. Persist the key first; a held send raises
    # PostApprovalPendingError and nothing is sent until it is approved.
    def send_message(idempotency_key:, **message)
      I.visible(idempotency_key, 128)
      I.require!(!message.key?(:recipients))
      body = I.composition(**message)
      Results.message(post("messages.send", body, idempotency_key))
    end

    # The group form of the same route: one to a hundred recipients that each own their variables.
    def send_group(idempotency_key:, recipients:, **message)
      I.visible(idempotency_key, 128)
      body = I.composition(recipients: recipients, **message)
      Results.group(post("messages.send", body, idempotency_key))
    end

    def preview(**message)
      I.require!(!message.key?(:recipients))
      Results.preview(post("messages.preview", I.composition(**message)))
    end

    def get_message(message_id)
      I.segment(message_id)
      Results.detail(get("messages.getMessage", { "message_id" => message_id }))
    end

    def list_messages(limit: nil, after_id: nil)
      Reports.page(get("messages.listMessages", {}, I.page(limit, after_id, "after_id")), "messages", "next_after_id")
    end

    # Searches one window. body_contains needs the workspace's body-search opt-in.
    def search_messages(from:, to:, status: nil, type: nil, limit: nil, after_id: nil, sort: "identifier",
                        body_contains: nil)
      values = I.filter(from: from, to: to, status: status, type: type).merge(I.page(limit, after_id, "after_id"))
      I.require!(%w[identifier recent].include?(sort))
      values["sort"] = "recent" if sort == "recent"
      unless body_contains.nil?
        I.require!(body_contains.is_a?(String) && body_contains.length.between?(2, 100))
        values["body_contains"] = body_contains
      end
      page = Reports.page(get("messages.searchMessages", {}, values), "messages", "next_after_id",
                          recent: sort == "recent")
      page.items.each { |item| Results.protocol!(item["resolved_type"] != "MMS" && item["media_count"].zero?) }
      page
    end

    def summarize_messages(from:, to:, status: nil, type: nil)
      values = I.filter(from: from, to: to, status: status, type: type)
      Reports.summary(get("messages.summarizeMessages", {}, values), values["from"], values["to"])
    end

    def message_metrics(until_time:, months: 1, type: nil)
      values = { "until" => I.time(until_time), "months" => I.integer(months, 1, 12).to_s }
      unless type.nil?
        I.require!(Inputs::CHANNELS.include?(type))
        values["type"] = type
      end
      Reports.metrics(get("messages.messageMetrics", {}, values), months)
    end

    def aggregate_messages(dimension:, from:, to:, status: nil, type: nil)
      I.require!(%w[day sender].include?(dimension))
      values = { "dimension" => dimension }.merge(I.filter(from: from, to: to, status: status, type: type))
      Aggregates.aggregate(get("messages.aggregateMessages", {}, values), dimension, from.getutc, to.getutc)
    end

    def export_messages(from:, to:, status: nil, type: nil)
      query = I.query(I.filter(from: from, to: to, status: status, type: type))
      Exports.download(@http, @key, "#{@p5}/v1/messages/export#{query}", "message-results.xlsx")
    end

    # Uploads one JPEG of at most 200,000 bytes as multipart/form-data.
    def create_media(content, idempotency_key:)
      I.visible(idempotency_key, 128)
      I.require!(content.is_a?(String) && content.bytesize.between?(1, 200_000))
      snapshot = content.b
      boundary = "msgmcp-#{SecureRandom.hex(16)}"
      boundary = "msgmcp-#{SecureRandom.hex(16)}" while snapshot.include?(boundary)
      body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"media\"\r\nContent-Type: image/jpeg\r\n\r\n".b +
             snapshot + "\r\n--#{boundary}--\r\n".b
      Results.media(post("messages.createMedia", body, idempotency_key,
                         content_type: "multipart/form-data; boundary=#{boundary}"))
    end

    def get_media(asset_id)
      I.segment(asset_id)
      Results.media(get("messages.getMedia", { "media_id" => asset_id }))
    end

    def list_senders(limit: nil, cursor: nil)
      Reports.page(get("senders.listSenders", {}, I.page(limit, cursor, "cursor")), "senders", "next_cursor")
    end

    def create_sender(canonical_sender)
      I.require!(I.e164?(canonical_sender))
      body = JsonCodec.write("canonical_sender" => canonical_sender)
      result = Reports.sender(post("senders.createSender", body))
      Results.protocol!(result.sender_mask[8..] == canonical_sender[-4..])
      result
    end

    def get_sender(sender_id)
      I.segment(sender_id)
      result = Reports.sender(get("senders.getSender", { "sender_id" => sender_id }))
      Results.protocol!(result.sender_id == sender_id)
      result
    end

    def list_sender_history(sender_id, limit: nil, cursor: nil)
      I.segment(sender_id)
      answer = get("senders.listSenderHistory", { "sender_id" => sender_id }, I.page(limit, cursor, "cursor"))
      Reports.sender_history(answer, limit)
    end

    def list_suppressions(sender_id: nil, limit: nil, cursor: nil)
      values = I.page(limit, cursor, "cursor")
      values["sender_id"] = I.visible(sender_id, 128) unless sender_id.nil?
      page = Reports.page(get("suppressions.listSuppressions", {}, values), "suppressions", "next_cursor")
      Results.protocol!(page.items.size <= (limit || 50))
      Results.protocol!(sender_id.nil? || page.items.all? { |row| row["sender_id"] == sender_id })
      page
    end

    def create_suppression(sender_id:, recipient:)
      I.visible(sender_id, 128)
      I.require!(I.e164?(recipient))
      body = JsonCodec.write("sender_id" => sender_id, "recipient" => recipient)
      status, answer = call("suppressions.createSuppression", {}, {}, body)
      result = Reports.suppression(answer)
      mask = result.recipient_mask
      Results.protocol!(result.sender_id == sender_id && mask.length == recipient.length &&
                        mask[-4..] == recipient[-4..] && result.state == "ACTIVE" &&
                        (status == 200 || (result.source == "customer" && result.version == 1)))
      result
    end

    def release_suppression(suppression_id, expected_version:)
      I.segment(suppression_id)
      version = I.integer(expected_version, 1, (2**63) - 2)
      result = Reports.suppression(post("suppressions.releaseSuppression", JsonCodec.write("expected_version" => version),
                                        path: { "suppression_id" => suppression_id }))
      Results.protocol!(result.suppression_id == suppression_id && result.source == "customer" &&
                        result.state == "RELEASED" && result.version == version + 1)
      result
    end

    def get_wallet_balance
      Results.wallet(get("billing.getWalletBalance"))
    end

    def get_current_pricing
      Aggregates.pricing(get("billing.getCurrentPricing"))
    end

    # Prices SMS or LMS; creation does not debit the wallet.
    def create_quote(product_code:, quantity:, idempotency_key:)
      I.visible(idempotency_key, 128)
      I.require!(Inputs::QUOTE_PRODUCTS.include?(product_code))
      I.integer(quantity, 1, 1_000_000)
      body = JsonCodec.write("product_code" => product_code, "quantity" => quantity)
      status, answer = call("billing.createQuote", {}, {}, body, idempotency_key)
      Results.quote(status, answer, product_code, quantity)
    end

    def list_wallet_entries(limit: nil, cursor: nil)
      Results.wallet_entries(get("billing.listWalletEntries", {}, I.wallet_page(limit, cursor)), limit)
    end

    def export_wallet_entries(from:, until_time:)
      values = I.filter(from: from, to: until_time)
      query = I.query("from" => values["from"], "until" => values["to"])
      Exports.download(@http, @key, "#{@public}/v1/wallet/entries/export#{query}", "wallet-ledger.xlsx")
    end

    private

    # One call of the generated operation with already checked, encoded inputs.
    def call(operation, path, query, body = nil, idempotency_key = nil, content_type = "application/json")
      @api.call_raw(OPERATIONS.fetch(operation), path, query, body && [body, content_type], idempotency_key)
    end

    def get(operation, path = {}, query = {})
      call(operation, path, query)[1]
    end

    def post(operation, body, idempotency_key = nil, path: {}, content_type: "application/json")
      call(operation, path, {}, body, idempotency_key, content_type)[1]
    end
  end
end
