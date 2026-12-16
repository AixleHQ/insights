# frozen_string_literal: true

require "rails_helper"

RSpec.describe InvoicesMailbox, type: :mailbox do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

  INBOX_DOMAIN = "invoices.test.example.com"

  before do
    stub_const("ENV", ENV.to_h.merge("INBOUND_EMAIL_DOMAIN" => INBOX_DOMAIN))
    # Raw MIME goes to the encrypted invoice store; stub it so mailbox tests don't
    # depend on a live bucket. A dedicated spec covers InvoiceRawStore itself.
    allow(InvoiceRawStore).to receive(:ensure_bucket_exists!)
    allow(InvoiceRawStore).to receive(:store).and_return("org/2026/09/28/00/abc.eml.enc")
  end

  def deliver(to:, from: "billing@anthropic.com", subject: "Your Anthropic invoice", message_id: nil, attachments: {})
    mail = Mail.new do
      from from
      to to
      subject subject
      body "Invoice body"
    end
    mail.message_id = message_id if message_id
    attachments.each { |name, content| mail.attachments[name] = content }
    receive_inbound_email_from_source(mail.to_s)
  end

  it "ingests a message addressed to a valid inbox token into a ProviderInvoice" do
    expect do
      deliver(to: connector.inbox_address)
    end.to change { connector.provider_invoices.count }.by(1)

    invoice = connector.provider_invoices.last
    expect(invoice.organization_id).to eq(organization.id)
    expect(invoice.from_address).to eq("billing@anthropic.com")
    expect(invoice.subject).to eq("Your Anthropic invoice")
    expect(invoice.raw_status).to eq("received")
    expect(invoice.source).to eq("inbound")
    expect(invoice.raw_key).to eq("org/2026/09/28/00/abc.eml.enc")
  end

  it "stores the raw MIME encrypted in the invoice store, scoped to the organization" do
    deliver(to: connector.inbox_address)

    expect(InvoiceRawStore).to have_received(:store).with(
      kind_of(String),
      hash_including(organization_id: organization.id)
    )
  end

  it "marks messages carrying a valid signed self-test marker as source self_test" do
    mail = Mail.new do
      from "billing-test@anthropic.com"
      to nil
      subject "[TEST] verification"
      body "synthetic"
    end
    mail.to = connector.inbox_address
    mail["X-DB90-Source"] = InvoicesMailbox.self_test_marker
    receive_inbound_email_from_source(mail.to_s)

    expect(connector.provider_invoices.last.source).to eq("self_test")
  end

  it "treats a forged plain self_test header as a real inbound message" do
    # The marker is signed, so an external sender cannot set X-DB90-Source: self_test
    # to skip parsing or hide from inbound counts.
    mail = Mail.new do
      from "billing-test@anthropic.com"
      to nil
      subject "[TEST] verification"
      body "synthetic"
    end
    mail.to = connector.inbox_address
    mail["X-DB90-Source"] = "self_test"
    receive_inbound_email_from_source(mail.to_s)

    expect(connector.provider_invoices.last.source).to eq("inbound")
  end

  it "attaches PDF attachments from the email" do
    deliver(to: connector.inbox_address, attachments: { "invoice.pdf" => "%PDF-1.4 fake" })
    invoice = connector.provider_invoices.last
    expect(invoice.attachments).to be_attached
    expect(invoice.attachments.first.filename.to_s).to eq("invoice.pdf")
  end

  it "records trust: verified and DKIM pass when the message carries an aligned DKIM result" do
    mail = Mail.new do
      from "billing@anthropic.com"
      to nil
      subject "Your Anthropic invoice"
      body "Invoice body"
    end
    mail.to = connector.inbox_address
    mail["Authentication-Results"] = "mx.google.com; dkim=pass header.d=anthropic.com; spf=pass; dmarc=pass"
    receive_inbound_email_from_source(mail.to_s)

    invoice = connector.provider_invoices.last
    expect(invoice.dkim_pass).to be(true)
    expect(invoice.trust).to eq("verified")
  end

  it "still ingests a forwarded (SPF-only) invoice but flags trust: forwarded" do
    mail = Mail.new do
      from "cfo@customer.com"
      to nil
      subject "Fwd: Your Anthropic invoice"
      body "Invoice body"
    end
    mail.to = connector.inbox_address
    mail["Authentication-Results"] = "mx.google.com; dkim=fail; spf=pass; dmarc=fail"
    expect do
      receive_inbound_email_from_source(mail.to_s)
    end.to change { connector.provider_invoices.count }.by(1)

    expect(connector.provider_invoices.last.trust).to eq("forwarded")
  end

  it "defaults to trust: unverified when no auth headers are present" do
    deliver(to: connector.inbox_address)
    expect(connector.provider_invoices.last.trust).to eq("unverified")
  end

  it "parses a well-formed receipt and marks it parsed with line items" do
    raw = Mail.read(Rails.root.join("spec/fixtures/anthropic_invoices/subscription.eml"))
    raw.to = connector.inbox_address
    receive_inbound_email_from_source(raw.to_s)

    invoice = connector.provider_invoices.last
    expect(invoice.parse_status).to eq("parsed")
    expect(invoice.invoice_number).to eq("TESTACCT-0002")
    expect(invoice.total.to_f).to eq(375.00)
    expect(invoice.parsed_lines.map { |l| l["kind"] }).to all(eq("subscription"))
  end

  it "flags a receipt whose lines do not sum to the total as needs_review" do
    raw = Mail.read(Rails.root.join("spec/fixtures/anthropic_invoices/total_mismatch.eml"))
    raw.to = connector.inbox_address
    receive_inbound_email_from_source(raw.to_s)

    expect(connector.provider_invoices.last.parse_status).to eq("needs_review")
  end

  it "resolves the token when a human-readable prefix is present" do
    connector.update!(config: { "inbox_local_part" => "acme" })
    expect(connector.inbox_address).to include("invoices+acme-")

    expect do
      deliver(to: connector.inbox_address)
    end.to change { connector.provider_invoices.count }.by(1)
  end

  it "is idempotent on re-delivery of the same message_id" do
    address = connector.inbox_address
    deliver(to: address, message_id: "<dup@anthropic.com>", subject: "First copy")
    expect do
      deliver(to: address, message_id: "<dup@anthropic.com>", subject: "Second copy (resend)")
    end.not_to change { connector.provider_invoices.count }
  end

  it "swallows a concurrent duplicate that races past the new_record? guard" do
    address = connector.inbox_address
    # First delivery persists the row.
    deliver(to: address, message_id: "<race@anthropic.com>", subject: "First copy")

    # Simulate a concurrent Action Mailbox retry: find_or_initialize_by returns a
    # fresh unsaved record (as it would before the winner commits), so the
    # new_record? guard passes and save! hits the unique index. The mailbox must
    # not bounce or re-raise — the duplicate is benign.
    fresh = connector.provider_invoices.new(
      organization_id: organization.id,
      message_id: "race@anthropic.com"
    )
    allow_any_instance_of(OrganizationConnector).to receive(:provider_invoices)
      .and_wrap_original do |orig, *args|
        relation = orig.call(*args)
        allow(relation).to receive(:find_or_initialize_by).and_return(fresh)
        relation
      end

    inbound = nil
    expect do
      inbound = deliver(to: address, message_id: "<race@anthropic.com>", subject: "Racing copy")
    end.not_to change { connector.provider_invoices.count }
    expect(inbound).not_to be_bounced
  end

  it "bounces mail for an unknown token" do
    inbound = deliver(to: "invoices+deadbeef@#{INBOX_DOMAIN}")
    expect(inbound).to be_bounced
    expect(ProviderInvoice.count).to eq(0)
  end

  it "bounces mail addressed to a different environment's domain even if the token matches" do
    # Same valid token, but delivered to a foreign domain (e.g. a staging address
    # arriving at production). The domain guard must reject it before persistence.
    foreign = connector.inbox_address.sub("@#{INBOX_DOMAIN}", "@invoices.staging.example.com")
    inbound = deliver(to: foreign)
    expect(inbound).to be_bounced
    expect(ProviderInvoice.count).to eq(0)
  end

  it "bounces mail for an inactive (disconnected) connector" do
    connector.update!(status: "disconnected", is_active: false)
    inbound = deliver(to: connector.inbox_address)
    expect(inbound).to be_bounced
    expect(ProviderInvoice.count).to eq(0)
  end
end
