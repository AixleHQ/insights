# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::OrganizationConnectors email_invoice", type: :request do
  let(:admin) { create(:user) }
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:admin_membership) { create(:organization_membership, user: admin, organization: organization, role: "owner") }
  let!(:member_membership) { create(:organization_membership, user: member, organization: organization, role: "member") }

  before do
    stub_const("ENV", ENV.to_h.merge("INBOUND_EMAIL_DOMAIN" => "invoices.test.example.com"))
    # Create/send_test route a synthetic self-test through the real InvoicesMailbox,
    # which persists raw MIME to the encrypted invoice store. Stub it so these
    # request specs don't reach a live bucket — InvoiceRawStore has its own spec.
    allow(InvoiceRawStore).to receive(:ensure_bucket_exists!)
    allow(InvoiceRawStore).to receive(:store).and_return("org/2026/09/28/00/abc.eml.enc")
  end

  describe "POST /connectors (email_invoice)" do
    it "creates a connected inbox with a generated forwarding address" do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: admin,
                         organization: organization,
                         params: { connector_type: "email_invoice" }

      expect(response).to have_http_status(:created)
      expect(json_data[:connectorType]).to eq("email_invoice")
      expect(json_data[:status]).to eq("connected")
      expect(json_data[:inboxAddress]).to match(/\Ainvoices\+[0-9a-f]+@/)
    end

    it "runs a self-test on create so the receive chain is verified immediately" do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: admin,
                         organization: organization,
                         params: { connector_type: "email_invoice" }

      connector = organization.organization_connectors.by_type("email_invoice").last
      expect(connector.provider_invoices.self_test.count).to eq(1)
      expect(connector.provider_invoices.inbound.count).to eq(0)
    end

    it "embeds the operator-chosen prefix in the address, capped to a safe length" do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: admin,
                         organization: organization,
                         params: { connector_type: "email_invoice", config: { inbox_local_part: "Acme Billing" } }

      expect(response).to have_http_status(:created)
      # "Acme Billing" -> "acme-billing" -> capped to 6 chars ("acme-b") so the full
      # local part stays within RFC 5321's 64-char limit.
      expect(json_data[:inboxLocalPart]).to eq("acme-b")
      expect(json_data[:inboxAddress]).to include("invoices+acme-b-")
    end

    it "does not 500 when config is sent as a string instead of an object" do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: admin,
                         organization: organization,
                         params: { connector_type: "email_invoice", config: "oops" }

      expect(response).to have_http_status(:created)
      expect(json_data[:inboxLocalPart]).to be_nil
    end

    it "forbids non-admins" do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: member,
                         organization: organization,
                         params: { connector_type: "email_invoice" }

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /connectors/:id (inbox_address visibility)" do
    let!(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

    it "exposes the secret inbox address to owners" do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                        user: admin,
                        organization: organization

      expect(response).to have_http_status(:ok)
      expect(json_data[:inboxAddress]).to be_present
    end

    it "hides the secret inbox address from non-admin members" do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                        user: member,
                        organization: organization

      expect(response).to have_http_status(:ok)
      expect(json_data[:inboxAddress]).to be_nil
    end
  end

  describe "POST /connectors/:id/send_test" do
    let!(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

    it "runs a synthetic inbound through the chain and reports delivery" do
      expect do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/send_test",
                           user: admin,
                           organization: organization
      end.to change { connector.provider_invoices.count }.by(1)

      expect_success
      expect(json_data[:success]).to be(true)
      expect(json_data[:invoice_id]).to be_present
      expect(connector.provider_invoices.last.source).to eq("self_test")
    end

    it "rejects non-email-invoice connectors" do
      github = create(:organization_connector, organization: organization, connector_type: "github")
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{github.id}/send_test",
                         user: admin,
                         organization: organization

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "reports a failed self-test instead of 500 when the pipeline raises" do
      allow(InvoiceRawStore).to receive(:store).and_raise(StandardError, "s3 down")

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/send_test",
                         user: admin,
                         organization: organization

      expect(response).to have_http_status(:ok)
      expect(json_data[:success]).to be(false)
    end

    it "throttles repeated self-tests on the same connector" do
      original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new

      6.times do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/send_test",
                           user: admin,
                           organization: organization
      end

      expect(response).to have_http_status(:too_many_requests)
      expect(json_response[:code]).to eq("rate_limit_exceeded")
    ensure
      Rails.cache = original_cache
    end
  end

  describe "POST /connectors/:id/regenerate_token" do
    let!(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

    it "rotates the token and changes the address" do
      old_address = connector.inbox_address

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/regenerate_token",
                         user: admin,
                         organization: organization

      expect_success
      expect(json_data[:inboxAddress]).not_to eq(old_address)
      expect(connector.reload.inbox_address).to eq(json_data[:inboxAddress])
    end
  end

  describe "PATCH /connectors/:id (disable + change prefix)" do
    let!(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

    it "updates the inbox prefix" do
      authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                          user: admin,
                          organization: organization,
                          params: { config: { inbox_local_part: "fin" } }

      expect_success
      expect(connector.reload.config["inbox_local_part"]).to eq("fin")
    end

    it "caps an over-long prefix on update so the address stays RFC-valid" do
      authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                          user: admin,
                          organization: organization,
                          params: { config: { inbox_local_part: "finance-department" } }

      expect_success
      expect(connector.reload.config["inbox_local_part"].length).to be <= 6
    end

    it "disables the inbox" do
      authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                          user: admin,
                          organization: organization,
                          params: { is_active: false }

      expect_success
      expect(connector.reload.is_active).to be(false)
    end
  end

  describe "GET /connectors/:id/inbox_status" do
    let!(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

    def deliver_real_invoice
      mail = Mail.new do
        from "billing@anthropic.com"
        subject "Real invoice"
        body "body"
      end
      mail.to = connector.inbox_address
      ApplicationMailbox.route(ActionMailbox::InboundEmail.create_and_extract_message_id!(mail.to_s))
    end

    it "reports no inbound and no self-test on a fresh inbox" do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/inbox_status",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_data[:self_test_passed]).to be(false)
      expect(json_data[:inbound_received_count]).to eq(0)
      expect(json_data[:last_inbound_received_at]).to be_nil
    end

    it "counts real forwarded invoices separately from the self-test" do
      deliver_real_invoice

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/inbox_status",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_data[:inbound_received_count]).to eq(1)
      expect(json_data[:last_inbound_received_at]).to be_present
    end
  end

  describe "POST /connectors/:id/disable and /enable" do
    let!(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

    it "soft-disables the connector while keeping the address" do
      old_address = connector.inbox_address

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/disable",
                         user: admin,
                         organization: organization

      expect_success
      connector.reload
      expect(connector.status).to eq("disconnected")
      expect(connector.is_active).to be(false)
      expect(connector.inbox_address).to eq(old_address)
    end

    it "re-enables a disabled connector with the same address" do
      old_address = connector.inbox_address
      connector.mark_disconnected!

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/enable",
                         user: admin,
                         organization: organization

      expect_success
      connector.reload
      expect(connector.status).to eq("connected")
      expect(connector.is_active).to be(true)
      expect(connector.inbox_address).to eq(old_address)
    end

    it "forbids non-admins" do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/disable",
                         user: member,
                         organization: organization

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "DELETE /connectors/:id preserves invoice history" do
    let!(:connector) { create(:organization_connector, :email_invoice, organization: organization) }

    it "nullifies the connector link but keeps the invoices" do
      invoice = connector.provider_invoices.create!(
        organization: organization,
        provider: "anthropic",
        message_id: "keep-me@example.com",
        received_at: Time.current,
        raw_status: "received",
        source: "inbound"
      )

      authenticated_delete "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                           user: admin,
                           organization: organization

      expect(OrganizationConnector.exists?(connector.id)).to be(false)
      invoice.reload
      expect(invoice.organization_connector_id).to be_nil
      expect(invoice.organization_id).to eq(organization.id)
    end
  end
end
