require "rails_helper"

RSpec.describe "Partner::V1::Connections claim", type: :request do
  let(:organization) { create(:organization, name: "Acme Org") }
  let(:owner) { create(:user) }
  let(:registered) { FlowDeployment.register!(name: "Hosted Flow", kind: "hosted") }
  let(:deployment) { registered.first }
  let(:deployment_secret) { registered.last }
  let(:path) { "/partner/v1/connections/claim" }
  let(:company) { { id: "company-1", name: "Acme Flow" } }

  def basic(id, secret)
    ActionController::HttpAuthentication::Basic.encode_credentials(id, secret)
  end

  def claim(code:, company: self.company, authorization: basic(deployment.id, deployment_secret), body: nil)
    headers = { "Content-Type" => "application/json" }
    headers["Authorization"] = authorization if authorization
    post path, params: (body || { code: code, company: company }).to_json, headers: headers
  end

  def issue_code(org = organization)
    FlowPairingCode.issue!(organization: org, user: owner).last
  end

  def response_json
    JSON.parse(response.body)
  end

  describe "happy path" do
    it "returns 201 with the connection id, a working secret and the organization" do
      claim(code: issue_code)

      expect(response).to have_http_status(:created)
      connector = OrganizationConnector.where(connector_type: "aixle_flow").last
      expect(response_json).to eq(
        "connection_id" => connector.id,
        "secret" => response_json["secret"],
        "organization" => { "id" => organization.id, "name" => "Acme Org" }
      )
      expect(response_json["secret"]).to start_with("aixle_flow_")
      expect(connector.token_hash).to eq(Digest::SHA256.hexdigest(response_json["secret"]))
    end

    it "accepts the code lowercase and without the dash" do
      claim(code: issue_code.delete("-").downcase)

      expect(response).to have_http_status(:created)
    end
  end

  describe "repeat claim for the same company" do
    it "returns the same connection id with a new secret" do
      claim(code: issue_code)
      first = response_json

      claim(code: issue_code)

      expect(response).to have_http_status(:created)
      expect(response_json["connection_id"]).to eq(first["connection_id"])
      expect(response_json["secret"]).not_to eq(first["secret"])
      connector = OrganizationConnector.find(first["connection_id"])
      expect(connector.token_hash).to eq(Digest::SHA256.hexdigest(response_json["secret"]))
      expect(connector.token_hash).not_to eq(Digest::SHA256.hexdigest(first["secret"]))
    end
  end

  describe "authentication" do
    let(:code) { issue_code }

    it "rejects a request without Authorization" do
      claim(code: code, authorization: nil)

      expect(response).to have_http_status(:unauthorized)
      expect(response_json).to eq("error" => "Unauthorized")
      expect(FlowPairingCode.redeemable.count).to eq(1)
    end

    it "rejects a wrong deployment secret" do
      claim(code: code, authorization: basic(deployment.id, "wrong"))

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a disabled deployment" do
      deployment.disable!

      claim(code: code)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects an unknown deployment id" do
      claim(code: code, authorization: basic(SecureRandom.uuid, deployment_secret))

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects malformed Authorization headers with 401, never 500" do
      malformed = [
        "Bearer #{deployment_secret}",
        "Basic",
        "Basic !!!not-base64!!!",
        "Basic #{Base64.strict_encode64('no-colon')}",
        "Basic #{Base64.strict_encode64('not-a-uuid:secret')}",
        "Basic #{Base64.strict_encode64("#{deployment.id}:")}",
        "Basic #{Base64.strict_encode64("\xff\xfe:\xff".b)}",
        "Basic #{Base64.encode64("#{deployment.id}:#{deployment_secret}")}x"
      ]

      malformed.each do |header|
        claim(code: code, authorization: header)
        expect(response).to have_http_status(:unauthorized), "expected 401 for #{header.inspect}"
      end
    end

    it "does not accept a connection secret on the claim endpoint" do
      connector = create(:organization_connector, :aixle_flow, organization: organization)

      claim(code: code, authorization: "Bearer #{connector.plaintext_token}")

      expect(response).to have_http_status(:unauthorized)
    end

    it "does not log the Authorization header or the secret" do
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      Rails.logger.broadcast_to(logger)

      claim(code: code, authorization: basic(deployment.id, "wrong-secret-value"))

      Rails.logger.stop_broadcasting_to(logger)
      expect(io.string).not_to include("wrong-secret-value")
      expect(io.string).not_to include(basic(deployment.id, "wrong-secret-value"))
      expect(io.string).not_to include(code)
    end
  end

  describe "validation" do
    it "answers 422 invalid_code for unknown, used and expired codes with the same body" do
      used = issue_code
      claim(code: used)
      expired = issue_code

      claim(code: "ZZZZ-ZZZZ")
      unknown_body = response.body
      expect(response).to have_http_status(:unprocessable_content)

      claim(code: used, company: { id: "company-2", name: "Other" })
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to eq(unknown_body)

      travel_to(16.minutes.from_now) do
        claim(code: expired)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to eq(unknown_body)
      end

      expect(JSON.parse(unknown_body)).to eq("error" => "invalid_code")
    end

    it "answers the same 422 for malformed and non-string codes" do
      [ nil, 12345678, [ "ABCD-EFGH" ], "short", "ABCD-EFGH9" ].each do |bad|
        claim(code: bad)
        expect(response).to have_http_status(:unprocessable_content)
        expect(response_json).to eq("error" => "invalid_code")
      end
    end

    it "answers 422 invalid_request when the company is missing or incomplete" do
      code = issue_code

      [ nil, {}, { id: "c1" }, { name: "Acme" }, { id: "", name: "Acme" }, { id: 1, name: "Acme" }, "company" ].each do |bad|
        claim(code: code, body: { code: code, company: bad })
        expect(response).to have_http_status(:unprocessable_content)
        expect(response_json).to eq("error" => "invalid_request")
      end
      expect(FlowPairingCode.redeemable.count).to eq(1)
    end

    it "answers 422 for an unparsable body" do
      post path,
           params: "{not json",
           headers: { "Content-Type" => "application/json", "Authorization" => basic(deployment.id, deployment_secret) }

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "answers the generic 422 for a code of a deactivated organization" do
      code = issue_code
      organization.update!(is_active: false)

      claim(code: code)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response_json).to eq("error" => "invalid_code")
    end
  end

  describe "a company connected to another organization" do
    it "answers 409 and leaves the code unredeemed" do
      claim(code: issue_code)
      other_org = create(:organization)
      code = issue_code(other_org)

      claim(code: code)

      expect(response).to have_http_status(:conflict)
      expect(response_json).to eq("error" => "company_already_connected")
      expect(FlowPairingCode.redeemable.where(organization: other_org).count).to eq(1)
    end
  end

  describe "rate limit" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
      Rails.cache = original
    end

    it "answers 429 with Retry-After after 10 claims per minute per deployment" do
      10.times { claim(code: "ZZZZ-ZZZZ") }
      expect(response).to have_http_status(:unprocessable_content)

      claim(code: "ZZZZ-ZZZZ")

      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
      expect(response_json).to eq("error" => "rate_limited")
    end

    it "limits each deployment separately" do
      10.times { claim(code: "ZZZZ-ZZZZ") }
      other = FlowDeployment.register!(name: "Other", kind: "self_hosted")

      claim(code: "ZZZZ-ZZZZ", authorization: basic(other.first.id, other.last))

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "does not count unauthenticated requests" do
      12.times { claim(code: "ZZZZ-ZZZZ", authorization: nil) }

      claim(code: "ZZZZ-ZZZZ")

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "audit and log hygiene" do
    it "writes an audit entry without the secret or the code" do
      code = issue_code

      expect { claim(code: code) }.to change { OrganizationAuditLog.where(action: "aixle_flow_connected").count }.by(1)

      serialized = OrganizationAuditLog.where(action: "aixle_flow_connected").last.to_json
      expect(serialized).not_to include(response_json["secret"])
      expect(serialized).not_to include(code.delete("-"))
    end

    it "filters the pairing code from request parameter logs" do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)

      expect(filter.filter({ "code" => "ABCD-EFGH", "company" => { "id" => "c1" } })["code"]).to eq("[FILTERED]")
    end
  end
end
