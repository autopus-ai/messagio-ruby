# frozen_string_literal: true

module Msgmcp
  # Immutable answer values of the API-key operations, built with the core Models.value type.
  # deferral, compliance_warnings, advertising and price are set only on send answers.
  Message = Models.value(:message_id, :state, :replayed, :resolved_type, :mode, :title_bytes, :body_bytes,
                         :media_count, :recipient_mask, :deferral, :compliance_warnings, :advertising, :price)
  MessageStatus = Models.value(:message_id, :state, :resolved_type, :mode, :title_bytes, :body_bytes,
                               :media_count, :recipient_mask)
  # A recipient the consent rules skip is a status with state "excluded" and only its mask.
  MessageGroup = Models.value(:replayed, :statuses, :deferral, :compliance_warnings)
  ComplianceWarning = Models.value(:code, :severity)
  Preview = Models.value(:resolved_type, :title, :body, :title_bytes, :body_bytes, :media_count,
                         :composition_digest, :compliance_warnings, :ad_keywords, :advertising, :price)
  # An advertising send asked inside 20:50-08:01 KST and reserved for the next 08:01.
  Deferral = Models.value(:status, :scheduled_at, :deferred_from)
  # What the server did to an ADVERTISEMENT; rendered_prefix/rendered_suffix are the exact inserted text.
  AdvertisingComposition = Models.value(:applied, :compose, :sender_name, :opt_out_number, :title_label_fix,
                                        :label_fix, :sender_inserted, :footer_appended, :rendered_prefix,
                                        :rendered_suffix, :added_bytes, :type_before, :type_after)
  # KRW minor units; unit/cost are nil without a published rate, before only when the type changed.
  MessagePrice = Models.value(:resolved_type, :unit_minor, :cost_minor, :before)
  PriceBefore = Models.value(:resolved_type, :unit_minor)
  MediaAsset = Models.value(:asset_id, :mime_type, :byte_count)
  Money = Models.value(:currency, :scale, :amount_minor)
  WalletBalance = Models.value(:posted, :held, :available)
  Quote = Models.value(:quote_id, :product_code, :quantity, :unit, :total, :expires_at, :replayed)
  WalletEntry = Models.value(:entry_id, :delta, :created_at)
  WalletEntriesPage = Models.value(:entries, :next_cursor)
  Sender = Models.value(:sender_id, :sender_mask, :registration_status, :registration_version, :review_state,
                        :policy_version, :effective_state)
  SenderHistoryEntry = Models.value(:policy_version, :operation, :reason, :registration_status, :review_state,
                                    :effective_state)
  SenderHistoryPage = Models.value(:events, :next_cursor)
  Suppression = Models.value(:suppression_id, :sender_id, :recipient_mask, :source, :state, :version)
  # A bounded page of validated JSON rows; pass next_cursor to request the next one.
  Page = Models.value(:items, :next_cursor)
  Download = Models.value(:content, :filename, :content_type)

  class Preview
    def inspect
      "#<struct Msgmcp::Preview redacted>"
    end
  end

  class Download
    def inspect
      "#<struct Msgmcp::Download filename=#{filename.inspect}>"
    end
  end
end
