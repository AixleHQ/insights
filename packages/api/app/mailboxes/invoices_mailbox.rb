# frozen_string_literal: true

# Receives forwarded provider invoices addressed to invoices+<token>@<domain>,
# resolves the token to an active email_invoice connector, and persists the raw
# message (envelope + attachments) as a ProviderInvoice. Parsing is a later step.
class InvoicesMailbox < ApplicationMailbox
  before_processing :resolve_connector

  def process
    return if @connector.nil? # bounced in before_processing

    invoice = @connector.provider_invoices.find_or_initialize_by(
      organization_id: @connector.organization_id,
      message_id: message_id
    )
    return unless invoice.new_record? # idempotent on re-delivery

    trust = Invoices::TrustEvaluator.call(mail)

    invoice.assign_attributes(
      provider: "anthropic",
      from_address: mail.from&.first,
      subject: mail.subject,
      received_at: mail.date || Time.current,
      raw_status: "received",
      source: message_source,
      dkim_pass: trust.dkim_pass,
      spf_pass: trust.spf_pass,
      dmarc_pass: trust.dmarc_pass,
      trust: trust.trust
    )
    InvoiceRawStore.ensure_bucket_exists!
    invoice.raw_key = InvoiceRawStore.store(
      inbound_email.raw_email.download,
      organization_id: @connector.organization_id,
      metadata: { "message-id" => message_id, "trust" => trust.trust }
    )
    apply_parse!(invoice) unless invoice.source == "self_test"
    attach_files(invoice)
    invoice.save!

    @connector.update_columns(last_sync_at: Time.current, updated_at: Time.current)
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
    # Concurrent Action Mailbox routing retries can both pass the new_record?
    # guard above and race to INSERT; the (organization_id, message_id) unique
    # index serialises them at the DB layer. The loser is a benign duplicate —
    # swallow it so it doesn't bounce, retry, or noise Rollbar.
    raise unless duplicate_message?(e)

    Rails.logger.info("[InvoicesMailbox] Skipped duplicate delivery for #{message_id}")
  end

  private

  # True when the error is the (organization_id, message_id) uniqueness violation
  # from a duplicate delivery — not some unrelated constraint we must not swallow.
  def duplicate_message?(error)
    case error
    when ActiveRecord::RecordInvalid
      error.record.errors.of_kind?(:message_id, :taken)
    when ActiveRecord::RecordNotUnique
      error.message.include?("index_provider_invoices_on_org_and_message_id")
    else
      false
    end
  end

  # Stage C: deterministically parse the receipt and run the integrity gate
  # (Σlines == total within a cent). A clean parse is `parsed` (projectable);
  # anything that fails the gate or doesn't match is `needs_review` — kept, never
  # projected as cost. Parse failures never bounce the message: the raw is already
  # stored and the row still records the trust posture.
  def apply_parse!(invoice)
    parsed = Invoices::AnthropicParser.call(mail)
    lines_sum = parsed.lines.sum { |l| l[:amount].to_f }
    gate_ok = parsed.total.present? && (lines_sum - parsed.total).abs <= ProviderInvoice::INTEGRITY_TOLERANCE

    invoice.assign_attributes(
      invoice_number: parsed.invoice_number,
      vendor_account_id: parsed.vendor_account_id,
      currency: parsed.currency,
      tax: parsed.tax,
      total: parsed.total,
      amount_paid: parsed.amount_paid,
      parsed_lines: parsed.lines,
      invoiced_at: parsed.invoiced_at,
      parse_status: gate_ok ? "parsed" : "needs_review"
    )
  rescue StandardError => e
    Rails.logger.warn("[InvoicesMailbox] Parse failed for #{message_id}: #{e.message}")
    invoice.parse_status = "needs_review"
  end

  def resolve_connector
    domain = OrganizationConnector.inbound_email_domain
    return bounce_with_reason("no inbound domain configured") if domain.nil?

    token = routing_token(domain)
    return bounce_with_reason("missing token or wrong domain") if token.blank?

    @connector = OrganizationConnector.active
      .by_type("email_invoice")
      .find_by(webhook_token: token)

    bounce_with_reason("unknown or inactive inbox") if @connector.nil?
  end

  # First recipient whose local part is invoices+<tag> AND whose domain matches
  # this environment's inbound domain; extract the token from the tag. The domain
  # check is a hard barrier so a message routed to another environment's domain
  # (e.g. a staging address hitting production) can never be ingested here.
  def routing_token(domain)
    recipients = Array(mail.to) + Array(mail.cc)
    recipients.each do |addr|
      local, _at, addr_domain = addr.to_s.downcase.partition("@")
      next unless local.start_with?("invoices+")
      next unless addr_domain == domain

      tag = local.delete_prefix("invoices+")
      return OrganizationConnector.inbox_token_from_tag(tag)
    end
    nil
  end

  def attach_files(invoice)
    mail.attachments.each do |attachment|
      invoice.attachments.attach(
        io: StringIO.new(attachment.body.decoded),
        filename: attachment.filename.presence || "attachment",
        content_type: attachment.mime_type
      )
    end
  end

  def message_id
    mail.message_id.presence || inbound_email.message_checksum
  end

  # Synthetic self-test messages carry a SIGNED marker header so an external sender
  # cannot forge `self_test` to skip parsing or hide from inbound counts. Only our own
  # #self_test_marker (minted with the app's message verifier) is honoured; any other
  # value — including a literal "self_test" — is treated as a real inbound message.
  def message_source
    raw = mail["X-DB90-Source"]&.value.to_s.strip
    self.class.valid_self_test_marker?(raw) ? "self_test" : "inbound"
  end

  class << self
    MARKER_PURPOSE = "invoice_self_test"

    # Signed token proving a message was minted by our own self-test path.
    def self_test_marker
      verifier.generate("self_test", purpose: MARKER_PURPOSE)
    end

    def valid_self_test_marker?(token)
      return false if token.blank?

      verifier.verify(token, purpose: MARKER_PURPOSE) == "self_test"
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      false
    end

    def verifier
      Rails.application.message_verifier(:invoice_self_test)
    end
  end

  def bounce_with_reason(reason)
    Rails.logger.info("[InvoicesMailbox] Bounced: #{reason} (to=#{Array(mail.to).join(', ')})")
    bounced!
    @connector = nil
  end
end
