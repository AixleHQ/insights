# frozen_string_literal: true

require "rails_helper"

# Transport-level authentication for the inbound-email ingress (AIX-821).
# Without a shared secret the endpoint would accept any POST, letting an attacker
# inject a forged invoice into a customer's billing data. Action Mailbox enforces
# HTTP Basic on the relay ingress when an ingress password is configured.
RSpec.describe "Action Mailbox relay ingress authentication", type: :request do
  let(:raw_email) do
    <<~EML
      From: billing@anthropic.com
      To: invoices+token@invoices.test
      Subject: Invoice
      Message-ID: <ingress-auth@test>

      body
    EML
  end

  around do |example|
    original = ActionMailbox.ingress
    ActionMailbox.ingress = :relay
    example.run
  ensure
    ActionMailbox.ingress = original
  end

  # Configure the ingress password the same way production does. We stub the
  # controller's password lookup directly (rather than ENV) so the test doesn't
  # depend on how the process reads its environment.
  before do
    allow_any_instance_of(ActionMailbox::BaseController)
      .to receive(:password).and_return("s3cret-ingress-pw")
  end

  it "rejects a POST with no credentials" do
    post "/rails/action_mailbox/relay/inbound_emails",
         params: raw_email, headers: { "Content-Type" => "message/rfc822" }

    expect(response).to have_http_status(:unauthorized)
  end

  it "rejects a POST with a wrong password" do
    creds = ActionController::HttpAuthentication::Basic.encode_credentials("actionmailbox", "wrong-pw")
    post "/rails/action_mailbox/relay/inbound_emails",
         params: raw_email,
         headers: { "Content-Type" => "message/rfc822", "Authorization" => creds }

    expect(response).to have_http_status(:unauthorized)
  end

  it "accepts a POST authenticated with the configured ingress password" do
    creds = ActionController::HttpAuthentication::Basic.encode_credentials("actionmailbox", "s3cret-ingress-pw")
    post "/rails/action_mailbox/relay/inbound_emails",
         params: raw_email,
         headers: { "Content-Type" => "message/rfc822", "Authorization" => creds }

    expect(response).to have_http_status(:no_content)
    expect(ActionMailbox::InboundEmail.count).to eq(1)
  end
end
