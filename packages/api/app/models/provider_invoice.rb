# frozen_string_literal: true

# Raw inbound provider invoice (step 1: ingest only). Holds the email envelope
# plus the original message/attachments via Active Storage. Parsing lives in a
# later step and will add extracted line-item columns.
class ProviderInvoice < ApplicationRecord
  RAW_STATUSES = %w[received bounced].freeze
  # Where the message came from: a real forwarded invoice vs. the synthetic
  # message the connector sends itself to verify the receive chain.
  SOURCES = %w[inbound self_test].freeze
  # Derived origin-authenticity posture (see Invoices::TrustEvaluator). Advisory —
  # a forwarded genuine invoice still ingests, just flagged for downstream review.
  TRUST_LEVELS = %w[verified forwarded unverified].freeze
  # Stage-C parse outcome. `parsed` = lines extracted and Σlines == total (safe to
  # project); `needs_review` = extracted but the integrity gate failed or nothing
  # matched — never projected as cost (better a missing number than a wrong one).
  PARSE_STATUSES = %w[unparsed parsed needs_review].freeze
  # Cent tolerance for the Σlines == total integrity gate.
  INTEGRITY_TOLERANCE = 0.01

  belongs_to :organization
  belongs_to :organization_connector, optional: true
  # Who manually vouched for a held (forwarded/unverified) invoice, if anyone.
  belongs_to :manually_verified_by, class_name: "User", optional: true

  # PDF/other attachments stay in Active Storage; the full raw MIME lives encrypted
  # in InvoiceRawStore (see raw_key) — a dedicated bucket with financial retention,
  # not the shared Active Storage bucket.
  has_many_attached :attachments

  validates :provider, presence: true
  validates :message_id, presence: true,
            uniqueness: { scope: :organization_id, message: "already ingested for this organization" }
  validates :received_at, presence: true
  validates :raw_status, presence: true, inclusion: { in: RAW_STATUSES }
  validates :source, presence: true, inclusion: { in: SOURCES }
  validates :trust, presence: true, inclusion: { in: TRUST_LEVELS }
  validates :parse_status, presence: true, inclusion: { in: PARSE_STATUSES }

  scope :received, -> { where(raw_status: "received") }
  scope :inbound, -> { where(source: "inbound") }
  scope :self_test, -> { where(source: "self_test") }
  # Origin-verified enough to trust the money without manual review.
  scope :verified, -> { where(trust: "verified") }
  # Ingested but held out of billed cost until a human confirms the source.
  scope :needs_trust_review, -> { where(trust: %w[forwarded unverified]) }
  # Manually vouched for by a human (layers on top of origin trust).
  scope :manually_verified, -> { where.not(manually_verified_at: nil) }
  # Everything safe to bill: origin-verified OR a human has confirmed the source.
  scope :trusted_for_billing, -> { where(trust: "verified").or(manually_verified) }
  # Parsed cleanly and integrity-checked — safe to project into billing.
  scope :parsed, -> { where(parse_status: "parsed") }
  # Parsed but flagged (integrity gate failed / unrecognized) — never projected.
  scope :needs_parse_review, -> { where(parse_status: "needs_review") }

  # Decrypts and returns the original raw MIME bytes on demand, or nil if the
  # message predates encrypted storage or has aged out of retention.
  def raw_mime
    return nil if raw_key.blank?

    InvoiceRawStore.fetch_bytes(raw_key)
  end

  # True once the origin is trusted enough to bill: either the auth headers held
  # (trust: verified) or a human has vouched for a held invoice.
  def trusted_for_billing?
    trust == "verified" || manually_verified_at.present?
  end

  # Human vouch for a held (forwarded/unverified) invoice. Idempotent.
  def verify!(user)
    return true if manually_verified_at.present?

    update!(manually_verified_at: Time.current, manually_verified_by: user)
  end
end
