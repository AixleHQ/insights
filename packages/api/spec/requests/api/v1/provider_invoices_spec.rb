# frozen_string_literal: true

require "rails_helper"

# Data-source traceability endpoints (AIX-821).
RSpec.describe "Api::V1::ProviderInvoices", type: :request do
  let(:member) { create(:user) }
  let(:owner) { create(:user) }
  let(:outsider) { create(:user) }
  let(:organization) { create(:organization) }
  let(:other_org) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: member, organization: organization, role: "member") }
  let!(:owner_membership) { create(:organization_membership, user: owner, organization: organization, role: "owner") }
  let!(:outsider_membership) { create(:organization_membership, user: outsider, organization: other_org, role: "member") }

  let!(:invoice) do
    organization.provider_invoices.create!(
      provider: "anthropic",
      message_id: "<inv-1@anthropic.com>",
      from_address: "billing@anthropic.com",
      subject: "Your Anthropic invoice",
      received_at: Time.current,
      raw_status: "received",
      source: "inbound",
      trust: "verified",
      raw_key: "org/2026/09/28/00/abc.eml.enc"
    )
  end

  describe "GET /api/v1/organizations/:organization_id/invoices" do
    it "lists inbound invoices for a member" do
      authenticated_get "/api/v1/organizations/#{organization.id}/invoices",
                        user: member, organization: organization

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:trust]).to eq("verified")
      expect(json_data.first[:hasOriginal]).to be(true)
    end

    it "filters by trust" do
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<fwd@x>", received_at: Time.current,
        raw_status: "received", source: "inbound", trust: "forwarded"
      )
      authenticated_get "/api/v1/organizations/#{organization.id}/invoices",
                        user: member, organization: organization, params: { trust: "forwarded" }

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:trust]).to eq("forwarded")
    end
  end

  describe "GET /api/v1/organizations/:organization_id/invoices/summary" do
    it "splits the current month into billed vs held totals" do
      # verified (billed) + forwarded (held), both parsed, this month
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<sum-v@x>", received_at: Time.current,
        raw_status: "received", source: "inbound", trust: "verified", parse_status: "parsed",
        total: 250.0, parsed_lines: [ { "kind" => "subscription", "amount" => 250.0 } ]
      )
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<sum-f@x>", received_at: Time.current,
        raw_status: "received", source: "inbound", trust: "forwarded", parse_status: "parsed",
        total: 950.0, parsed_lines: [ { "kind" => "extra_usage", "amount" => 950.0 } ]
      )

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/summary",
                        user: member, organization: organization

      expect_success
      expect(json_data[:billedTotal]).to eq(250.0)
      expect(json_data[:heldTotal]).to eq(950.0)
    end

    it "splits the billed total into seat vs extra-usage cost" do
      # One billed invoice mixing a subscription (seat) line and an auto-recharge
      # (extra_usage) line — the header breaks the billed figure into its two drivers.
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<sum-mix@x>", received_at: Time.current,
        raw_status: "received", source: "inbound", trust: "verified", parse_status: "parsed",
        total: 350.0, parsed_lines: [
          { "kind" => "subscription", "amount" => 250.0 },
          { "kind" => "extra_usage", "amount" => 100.0 }
        ]
      )

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/summary",
                        user: member, organization: organization

      expect_success
      expect(json_data[:billedTotal]).to eq(350.0)
      expect(json_data[:billedSeatTotal]).to eq(250.0)
      expect(json_data[:billedExtraTotal]).to eq(100.0)
    end

    it "rolls an invoice up by its invoiced_at month, not its received_at" do
      # Forwarded today (this month) but paid last month — it must land in last month's
      # bucket, so it does NOT count toward the current-month billed total.
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<sum-lastmonth@x>", received_at: Time.current,
        invoiced_at: 1.month.ago.beginning_of_month + 5.days,
        raw_status: "received", source: "inbound", trust: "verified", parse_status: "parsed",
        total: 500.0, parsed_lines: [ { "kind" => "subscription", "amount" => 500.0 } ]
      )

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/summary",
                        user: member, organization: organization

      expect_success
      expect(json_data[:billedTotal]).to eq(0.0)
    end
  end

  describe "PATCH /api/v1/organizations/:organization_id/invoices/:id/verify" do
    let!(:held) do
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<held@x>", received_at: Time.current,
        raw_status: "received", source: "inbound", trust: "forwarded", parse_status: "parsed",
        total: 500.0, parsed_lines: [ { "kind" => "extra_usage", "amount" => 500.0 } ]
      )
    end

    it "lets an owner vouch for a held invoice so it becomes billable" do
      authenticated_patch "/api/v1/organizations/#{organization.id}/invoices/#{held.id}/verify",
                          user: owner, organization: organization

      expect_success
      expect(json_data[:trustedForBilling]).to be(true)
      expect(held.reload.manually_verified_at).to be_present
      expect(held.manually_verified_by_id).to eq(owner.id)
    end

    it "forbids a plain member from verifying" do
      authenticated_patch "/api/v1/organizations/#{organization.id}/invoices/#{held.id}/verify",
                          user: member, organization: organization

      expect(response).to have_http_status(:forbidden)
      expect(held.reload.manually_verified_at).to be_nil
    end
  end

  describe "GET /api/v1/organizations/:organization_id/invoices/seat_timeline" do
    it "returns the reconstructed seat timeline with a self-check flag" do
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<sub@x>", received_at: 10.days.ago,
        raw_status: "received", source: "inbound", trust: "verified", parse_status: "parsed",
        parsed_lines: [ { "kind" => "subscription", "qty" => 10, "amount" => 250.0 } ]
      )

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/seat_timeline",
                        user: member, organization: organization

      expect_success
      expect(json_data[:finalSeats]).to eq(10)
      expect(json_data[:consistent]).to be(true)
      expect(json_data[:entries].first[:seatsAfter]).to eq(10)
    end

    it "breaks the timeline down by plan tier (premium/standard)" do
      organization.provider_invoices.create!(
        provider: "anthropic", message_id: "<tiered@x>", received_at: 10.days.ago,
        raw_status: "received", source: "inbound", trust: "verified", parse_status: "parsed",
        parsed_lines: [
          { "kind" => "subscription", "qty" => 28, "amount" => 3500.0, "tier" => "premium" },
          { "kind" => "subscription", "qty" => 115, "amount" => 2875.0, "tier" => "standard" }
        ]
      )

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/seat_timeline",
                        user: member, organization: organization

      expect_success
      expect(json_data[:finalSeats]).to eq(143)
      expect(json_data[:finalSeatsByTier]).to eq(premium: 28, standard: 115)
      expect(json_data[:entries].first[:seatsAfterByTier]).to eq(premium: 28, standard: 115)
    end

    it "scopes the timeline to the caller's organization (no cross-tenant read)" do
      # Outsider is only a member of other_org; hitting this org's timeline is
      # rejected before any data is read.
      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/seat_timeline",
                        user: outsider, organization: organization

      expect(response).to have_http_status(:not_found).or have_http_status(:forbidden)
    end
  end

  describe "GET /api/v1/organizations/:organization_id/invoices/:id/original" do
    it "streams the decrypted original MIME" do
      allow(InvoiceRawStore).to receive(:fetch_bytes).with(invoice.raw_key).and_return("From: billing@anthropic.com\r\n\r\nbody")

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/#{invoice.id}/original",
                        user: member, organization: organization

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("message/rfc822")
      expect(response.body).to include("billing@anthropic.com")
    end

    it "returns 404 when the original has aged out of retention" do
      allow(InvoiceRawStore).to receive(:fetch_bytes).and_return(nil)

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/#{invoice.id}/original",
                        user: member, organization: organization

      expect(response).to have_http_status(:not_found)
    end

    it "does not leak an invoice belonging to another organization" do
      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/#{invoice.id}/original",
                        user: outsider, organization: other_org

      # Scoped to current_organization → not found rather than a cross-tenant read.
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /api/v1/organizations/:organization_id/invoices/:id/attachments/:index" do
    it "streams an attached PDF by index for a member" do
      invoice.attachments.attach(
        io: StringIO.new("%PDF-1.4 fake invoice"),
        filename: "invoice.pdf",
        content_type: "application/pdf"
      )

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/#{invoice.id}/attachments/0",
                        user: member, organization: organization

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("%PDF-1.4")
    end

    it "returns 404 for an out-of-range attachment index" do
      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/#{invoice.id}/attachments/5",
                        user: member, organization: organization

      expect(response).to have_http_status(:not_found)
    end

    it "does not serve an attachment across organizations" do
      invoice.attachments.attach(
        io: StringIO.new("%PDF-1.4 fake invoice"),
        filename: "invoice.pdf",
        content_type: "application/pdf"
      )

      authenticated_get "/api/v1/organizations/#{organization.id}/invoices/#{invoice.id}/attachments/0",
                        user: outsider, organization: other_org

      expect(response).to have_http_status(:not_found)
    end
  end
end
