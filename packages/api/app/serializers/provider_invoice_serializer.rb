# frozen_string_literal: true

class ProviderInvoiceSerializer < BaseSerializer
  attributes :id, :provider, :message_id, :from_address, :subject, :raw_status, :source
  timestamps
  datetime_attribute :received_at

  attribute :organization_id do |invoice|
    invoice.organization_id
  end

  # Origin-verification posture (see Invoices::TrustEvaluator).
  attributes :trust, :dkim_pass, :spf_pass, :dmarc_pass

  # Manual review: whether a human vouched for a held invoice, and the resulting
  # billing eligibility (origin-verified OR manually verified).
  datetime_attribute :manually_verified_at

  attribute :trusted_for_billing do |invoice|
    invoice.trusted_for_billing?
  end

  # Parse outcome + extracted invoice facts (Stage C).
  attributes :parse_status, :invoice_number, :vendor_account_id, :currency, :parsed_lines

  attribute :total do |invoice|
    invoice.total&.to_f
  end

  attribute :amount_paid do |invoice|
    invoice.amount_paid&.to_f
  end

  # Whether the original raw MIME is still available (present + within retention).
  attribute :has_original do |invoice|
    invoice.raw_key.present?
  end

  # Attachment filenames for building traceability links (index = position).
  attribute :attachments do |invoice|
    invoice.attachments.map.with_index do |att, idx|
      { index: idx, filename: att.filename.to_s, content_type: att.content_type, byte_size: att.byte_size }
    end
  end
end
