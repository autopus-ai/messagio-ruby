# frozen_string_literal: true

require "securerandom"

module Msgmcp
  # A refused item: index points into the caller's own list. dropped_consent is not a failure.
  CrmRejection = Models.value(:index, :code)
  CrmSingleResult = Models.value(:accepted, :duplicate, :rejected, :event_id)
  # unsent lists caller indexes never delivered because a request failed; error is that failure.
  CrmBatchResult = Models.value(:accepted, :duplicate, :rejected, :event_ids, :unsent, :error)

  # CRM event ingest from a customer backend with a secret key (contracts/v1/crm-ingest). The
  # routes are write-only. Items are checked locally in the contract's precedence order and a
  # batch is cut into requests within the 500-item and 512 KB caps. Retries are opt-in: ingest
  # deduplicates on event_id, so up to ten retries of 429, 5xx and network failures are safe.
  class CrmIngestClient
    SECRET_KEY = /\Amsk_ev_[0-9a-f]{32}\.[A-Za-z0-9_-]{43}\z/.freeze
    SINGLE_MAX_BYTES = 32_768
    BATCH_MAX_ITEMS = 500
    BATCH_MAX_BYTES = 524_288
    CALL_MAX_ITEMS = 10_000
    ENVELOPE = JsonCodec.write("batch" => [], "sent_at" => "0000-00-00T00:00:00.000Z").bytesize

    def initialize(base_url:, secret_key:, max_retries: 0, timeout: Defaults::TIMEOUT, now: nil, sleeper: nil, random: nil)
      base = Transport.origin(base_url)
      Validate.require!(secret_key.is_a?(String) && SECRET_KEY.match?(secret_key))
      Validate.require!(max_retries.is_a?(Integer) && max_retries.between?(0, 10))
      @now = now || -> { Time.now }
      @transport = CrmTransport.new(base, secret_key, Transport.new(secret_key, timeout: timeout), max_retries,
                                    sleeper || ->(seconds) { sleep(seconds) }, random || -> { rand })
    end

    def inspect
      "#<Msgmcp::CrmIngestClient credentials=redacted>"
    end

    def track(item)
      single("/v1/track", "track", item)
    end

    def identify(item)
      single("/v1/identify", "identify", item)
    end

    # Sends every valid item in order; each needs "type" => "track" or "identify". A request that
    # fails as a whole stops delivery and returns the remaining indexes as unsent.
    def batch(items)
      Validate.require!(items.is_a?(Array) && items.size.between?(1, CALL_MAX_ITEMS))
      prepared = items.map { |item| prepare(item.is_a?(Hash) ? (item["type"] || item[:type]) : nil, item) }
      rejected = []
      valid = []
      prepared.each_with_index { |(_, code), index| code ? rejected << CrmRejection.new(index: index, code: code) : valid << index }
      sizes = valid.map { |index| CrmValidation.json_bytes(prepared[index][0]) }
      split = CrmBatch.split(sizes, max_items: BATCH_MAX_ITEMS, max_bytes: BATCH_MAX_BYTES, overhead: ENVELOPE)
      split[:oversize].each { |position| rejected << CrmRejection.new(index: valid[position], code: "item_too_large") }
      accepted = duplicate = 0
      unsent = []
      error = nil
      split[:chunks].each do |positions|
        chunk = positions.map { |position| valid[position] }
        next unsent.concat(chunk) if error

        begin
          body = chunk.map { |index| prepared[index][0] }
          answer = @transport.post("/v1/batch", chunk.size) { JsonCodec.write("batch" => body, "sent_at" => instant) }
        rescue Error => e
          error = e
          unsent.concat(chunk)
          next
        end
        accepted += answer[0]
        duplicate += answer[1]
        answer[2].each { |row| rejected << CrmRejection.new(index: chunk[row.index], code: row.code) }
      end
      CrmBatchResult.new(accepted: accepted, duplicate: duplicate, rejected: rejected.sort_by(&:index).freeze,
                         event_ids: prepared.map { |item, _| item["event_id"].to_s }.freeze,
                         unsent: unsent.freeze, error: error)
    end

    private

    def single(path, kind, source)
      item, code = prepare(kind, source)
      Msgmcp.fail!(ValidationError.new(code)) if code
      body = -> { JsonCodec.write(item.merge("sent_at" => instant)) }
      Msgmcp.fail!(ValidationError.new("item_too_large")) if body.call.bytesize > SINGLE_MAX_BYTES
      accepted, duplicate, rows = @transport.post(path, 1) { body.call }
      CrmSingleResult.new(accepted: accepted, duplicate: duplicate, rejected: rows.freeze, event_id: item["event_id"])
    end

    # Copies the caller's members (Symbol or String keys), mints event_id and timestamp when
    # absent, then validates. A caller-supplied id is kept as given, even malformed, so
    # validation refuses it rather than this client replacing the caller's dedup identity.
    def prepare(kind, source)
      members = source.is_a?(Hash) ? stringify(source) : {}
      item = { "type" => kind }
      members.each { |key, value| item[key] = value unless key == "type" }
      item["event_id"] = members.key?("event_id") ? members["event_id"] : SecureRandom.uuid
      stamp = members["timestamp"]
      item["timestamp"] = CrmBatch.format_instant(stamp) if stamp.is_a?(Time)
      item["timestamp"] = instant if stamp.nil?
      return [item, "item_invalid"] unless source.is_a?(Hash) && %w[track identify].include?(kind)

      code = CrmValidation.validate(item)
      return [item, code] if code

      now = instant
      window = CrmBatch.adjust_clock(received_at: now, sent_at: now, timestamp: item["timestamp"])
      [item, window[:outcome] == "too_old" ? "too_old" : nil]
    end

    # Symbol keys become the String keys the wire carries, at every depth.
    def stringify(value)
      case value
      when Hash then value.to_h { |key, item| [key.is_a?(Symbol) ? key.to_s : key, stringify(item)] }
      when Array then value.map { |item| stringify(item) }
      else value
      end
    end

    def instant
      value = CrmBatch.format_instant(@now.call)
      Validate.require!(CrmValidation::TIMESTAMP.match?(value))
      value
    end
  end
end
