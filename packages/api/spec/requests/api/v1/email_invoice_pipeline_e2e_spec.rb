# frozen_string_literal: true

require "rails_helper"

# End-to-end acceptance of the email invoice pipeline (AIX-821 AC#1):
# a forwarded receipt POSTed to the authenticated relay ingress is received,
# trust-evaluated, stored (encrypted), parsed, integrity-gated, and projected
# into billing_line_items. Exercises the real chain in one pass — ingress
# controller -> ApplicationMailbox routing -> InvoicesMailbox -> ProviderInvoice
# -> Billing::LineItemProjector -> BillingLineItem.
RSpec.describe "Email invoice pipeline (end to end)", type: :request do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

  let(:inbound_domain) { "invoices.test.example.com" }
  let(:ingress_password) { "s3cret-ingress-pw" }

  # Freeze the clock inside the fixtures' invoice dates (Aug 21 - Sep 21, 2026) so
  # the projector's rolling 60.days.ago..today window always covers them. Without
  # this the suite is a time-bomb: subscription.eml (Aug 21) drops out of the window
  # on Oct 21 and the projection assertion fails on that date alone (AIX-821).
  around do |example|
    original = ActionMailbox.ingress
    ActionMailbox.ingress = :relay
    travel_to(Date.new(2026, 9, 25)) { example.run }
  ensure
    ActionMailbox.ingress = original
  end

  before do
    stub_const("ENV", ENV.to_h.merge("INBOUND_EMAIL_DOMAIN" => inbound_domain))
    allow_any_instance_of(ActionMailbox::BaseController).to receive(:password).and_return(ingress_password)
    # No live bucket in CI: capture the encrypted store call, return a stable key.
    allow(InvoiceRawStore).to receive(:ensure_bucket_exists!)
    allow(InvoiceRawStore).to receive(:store).and_return("org/2026/09/28/00/e2e.eml.enc")
  end

  # Rebuild a fixture addressed to this connector's real inbox at the test domain.
  def fixture_addressed_to_inbox(fixture)
    mail = Mail.read(Rails.root.join("spec/fixtures/anthropic_invoices/#{fixture}"))
    mail.to = connector.inbox_address
    mail.to_s
  end

  def post_to_ingress(raw)
    creds = ActionController::HttpAuthentication::Basic.encode_credentials("actionmailbox", ingress_password)
    perform_enqueued_jobs do
      post "/rails/action_mailbox/relay/inbound_emails",
           params: raw,
           headers: { "Content-Type" => "message/rfc822", "Authorization" => creds }
    end
  end

  it "ingests, stores, parses, integrity-gates, and projects a subscription receipt" do
    expect do
      post_to_ingress(fixture_addressed_to_inbox("subscription.eml"))
    end.to change { organization.provider_invoices.count }.by(1)

    expect(response).to have_http_status(:no_content)

    invoice = organization.provider_invoices.last
    # Received + stored encrypted
    expect(invoice.raw_status).to eq("received")
    expect(invoice.raw_key).to eq("org/2026/09/28/00/e2e.eml.enc")
    expect(InvoiceRawStore).to have_received(:store).with(kind_of(String), hash_including(organization_id: organization.id))
    # Verified (fixture carries aligned DKIM/SPF/DMARC)
    expect(invoice.trust).to eq("verified")
    # Parsed + integrity gate held (Σlines == total)
    expect(invoice.parse_status).to eq("parsed")
    expect(invoice.total.to_f).to eq(375.0)

    # Projected into billing_line_items via the registered InvoiceAdapter.
    expect do
      Billing::LineItemProjector.call(organization: organization, start_date: 60.days.ago.to_date, end_date: Date.current)
    end.to change(BillingLineItem, :count).by(1)

    row = BillingLineItem.last
    expect(row.provider).to eq("anthropic")
    expect(row.billing_model).to eq("seat")
    expect(row.cost_usd).to eq(375.0)
    expect(row.metadata.dig("source_ref", "provider_invoice_id")).to eq(invoice.id)
  end

  it "projects an extra_usage receipt as a usage cost row" do
    post_to_ingress(fixture_addressed_to_inbox("extra_usage.eml"))
    invoice = organization.provider_invoices.last
    expect(invoice.parse_status).to eq("parsed")

    Billing::LineItemProjector.call(organization: organization, start_date: 60.days.ago.to_date, end_date: Date.current)

    usage = BillingLineItem.find_by(billing_model: "usage")
    expect(usage.cost_usd).to eq(950.0)
  end

  it "ingests a forwarded (SPF-only) invoice but holds it out of billed cost" do
    raw = Mail.read(Rails.root.join("spec/fixtures/anthropic_invoices/subscription.eml"))
    raw.to = connector.inbox_address
    # Replace the fixture's aligned auth result with an SPF-only (forwarded) posture.
    raw["Authentication-Results"] = nil
    raw["Authentication-Results"] = "mx.example.test; dkim=fail; spf=pass; dmarc=fail"

    creds = ActionController::HttpAuthentication::Basic.encode_credentials("actionmailbox", ingress_password)
    perform_enqueued_jobs do
      post "/rails/action_mailbox/relay/inbound_emails", params: raw.to_s,
           headers: { "Content-Type" => "message/rfc822", "Authorization" => creds }
    end

    invoice = organization.provider_invoices.last
    expect(invoice.trust).to eq("forwarded")

    # The adapter only projects verified+parsed cost; forwarded stays out of billing.
    # (parse still succeeds, but trust gating keeps it out of billed cost.)
    Billing::LineItemProjector.call(organization: organization, start_date: 60.days.ago.to_date, end_date: Date.current)
    projected = BillingLineItem.where("metadata -> 'source_ref' ->> 'provider_invoice_id' = ?", invoice.id).exists?
    expect(projected).to be(false)
  end

  it "does not duplicate on re-delivery of the same message" do
    raw = fixture_addressed_to_inbox("subscription.eml")
    post_to_ingress(raw)
    expect do
      post_to_ingress(raw)
    end.not_to change { organization.provider_invoices.inbound.count }
  end
end
