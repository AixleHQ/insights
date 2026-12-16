require "rails_helper"

RSpec.describe "Partner::V1::Connection", type: :request do
  let(:organization) { create(:organization) }
  let!(:connector) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:secret) { connector.plaintext_token }

  def bearer(token)
    { "Authorization" => "Bearer #{token}", "Content-Type" => "application/json" }
  end

  def rotate(token = secret)
    post "/partner/v1/connection/rotate", headers: bearer(token)
  end

  def disconnect(token = secret)
    delete "/partner/v1/connection", headers: bearer(token)
  end

  def projects(token = secret)
    get "/partner/v1/connection/projects", headers: bearer(token)
  end

  def response_json
    JSON.parse(response.body)
  end

  describe "authentication" do
    it "answers 401 on every endpoint without credentials" do
      post "/partner/v1/connection/rotate"
      expect(response).to have_http_status(:unauthorized)
      delete "/partner/v1/connection"
      expect(response).to have_http_status(:unauthorized)
      get "/partner/v1/connection/projects"
      expect(response).to have_http_status(:unauthorized)
      expect(response_json).to eq("error" => "Unauthorized")
    end

    it "answers 401 for a wrong secret" do
      projects("aixle_flow_#{SecureRandom.hex(32)}")

      expect(response).to have_http_status(:unauthorized)
    end

    it "answers 401 for Basic and malformed headers, never 500" do
      deployment, deployment_secret = FlowDeployment.register!(name: "Hosted", kind: "hosted")

      [
        ActionController::HttpAuthentication::Basic.encode_credentials(deployment.id, deployment_secret),
        "Bearer",
        "Bearer ",
        "Token #{secret}",
        secret
      ].each do |header|
        get "/partner/v1/connection/projects", headers: { "Authorization" => header }
        expect(response).to have_http_status(:unauthorized), "expected 401 for #{header.inspect}"
      end
    end

    it "does not accept an OTLP ingest token" do
      otel = create(:organization_connector, :otel, organization: organization)

      projects(otel.plaintext_token)

      expect(response).to have_http_status(:unauthorized)
    end

    it "does not let a connection secret authenticate OTLP ingest" do
      post "/api/v1/otel/logs", headers: bearer(secret), params: { resourceLogs: [] }.to_json

      expect(response).to have_http_status(:unauthorized)
    end

    it "answers 401 on every endpoint once the organization is deactivated" do
      organization.update!(is_active: false)

      projects
      expect(response).to have_http_status(:unauthorized)
      rotate
      expect(response).to have_http_status(:unauthorized)
      disconnect
      expect(response).to have_http_status(:unauthorized)
      expect(connector.reload.status).to eq("connected")
    end

    it "does not log the secret or the Authorization header" do
      io = StringIO.new
      logger = ActiveSupport::Logger.new(io)
      Rails.logger.broadcast_to(logger)

      projects("aixle_flow_unknown-secret-value")
      projects(secret)

      Rails.logger.stop_broadcasting_to(logger)
      expect(io.string).not_to include("aixle_flow_unknown-secret-value")
      expect(io.string).not_to include(secret)
    end

    it "touches last_sync_at on an authenticated request" do
      connector.update_columns(last_sync_at: nil)

      projects

      expect(connector.reload.last_sync_at).to be_within(1.minute).of(Time.current)
    end
  end

  describe "GET /partner/v1/connection/projects" do
    it "lists the active projects of the organization only" do
      active = create(:project, organization: organization, name: "Alpha")
      create(:project, :inactive, organization: organization, name: "Archived")
      create(:project, organization: create(:organization), name: "Other org")

      projects

      expect(response).to have_http_status(:ok)
      expect(response_json).to eq("projects" => [ { "id" => active.id, "name" => "Alpha" } ])
    end

    it "answers 200 with an empty list when the organization has no active projects" do
      projects

      expect(response).to have_http_status(:ok)
      expect(response_json).to eq("projects" => [])
    end
  end

  describe "POST /partner/v1/connection/rotate" do
    it "returns a new secret and keeps the old one valid for an hour" do
      rotate
      new_secret = response_json["secret"]

      expect(response).to have_http_status(:ok)
      expect(new_secret).to start_with("aixle_flow_")
      expect(new_secret).not_to eq(secret)
      expect(connector.reload.token_hash).to eq(Digest::SHA256.hexdigest(new_secret))

      projects(new_secret)
      expect(response).to have_http_status(:ok)
      projects(secret)
      expect(response).to have_http_status(:ok)
    end

    it "rejects the old secret after the hour and attributes the rejection to the connector" do
      rotate

      travel_to(61.minutes.from_now) do
        projects(secret)

        expect(response).to have_http_status(:unauthorized)
        expect(connector.reload.config["rejected_count"]).to eq(1)
        expect(connector.config["last_reject_reason"]).to eq("rotated_token")
      end
    end

    it "accepts the old secret just inside the hour" do
      rotate

      travel_to(59.minutes.from_now) do
        projects(secret)

        expect(response).to have_http_status(:ok)
      end
    end

    it "lets Flow recover a lost response by rotating with the grace secret" do
      rotate
      lost_secret = response_json["secret"]

      rotate(secret)
      recovered = response_json["secret"]

      expect(response).to have_http_status(:ok)
      expect(recovered).not_to eq(lost_secret)
      projects(recovered)
      expect(response).to have_http_status(:ok)
      projects(lost_secret)
      expect(response).to have_http_status(:unauthorized)
      projects(secret)
      expect(response).to have_http_status(:ok)
    end

    it "limits rotation to 5 per hour with Retry-After" do
      token = secret
      5.times do
        rotate(token)
        expect(response).to have_http_status(:ok)
        token = response_json["secret"]
      end

      rotate(token)

      expect(response).to have_http_status(:too_many_requests)
      expect(response.headers["Retry-After"].to_i).to be_between(1, 3600)
      expect(response_json).to eq("error" => "rate_limited")
    end

    it "allows rotating again once the hour has passed" do
      token = secret
      5.times do
        rotate(token)
        token = response_json["secret"]
      end

      travel_to(61.minutes.from_now) do
        rotate(token)

        expect(response).to have_http_status(:ok)
      end
    end

    it "writes an audit entry without the secret" do
      expect { rotate }.to change { OrganizationAuditLog.where(action: "aixle_flow_secret_rotated").count }.by(1)

      log = OrganizationAuditLog.where(action: "aixle_flow_secret_rotated").last
      expect(log.organization).to eq(organization)
      expect(log.resource_id).to eq(connector.id)
      expect(log.to_json).not_to include(response_json["secret"])
      expect(log.to_json).not_to include(secret)
    end

    it "records the last rotation on the connector" do
      rotate

      expect(connector.reload.aixle_flow_summary[:lastRotatedAt]).to be_present
    end
  end

  describe "DELETE /partner/v1/connection" do
    it "answers 204, revokes the secret at once and clears the hashes" do
      disconnect

      expect(response).to have_http_status(:no_content)
      connector.reload
      expect(connector.status).to eq("disconnected")
      expect(connector.token_hash).to be_nil
      expect(connector.config).not_to include("grace_token_hash")

      projects
      expect(response).to have_http_status(:unauthorized)
    end

    it "answers 401 on a repeat call, which Flow treats as confirmation" do
      disconnect
      disconnect

      expect(response).to have_http_status(:unauthorized)
    end

    it "attributes the repeat call to the disconnected connector" do
      disconnect
      disconnect

      expect(connector.reload.config["last_reject_reason"]).to eq("connector_disconnected")
    end

    it "accepts the grace secret within the hour and revokes both secrets" do
      rotate
      new_secret = response_json["secret"]

      disconnect(secret)

      expect(response).to have_http_status(:no_content)
      projects(new_secret)
      expect(response).to have_http_status(:unauthorized)
      projects(secret)
      expect(response).to have_http_status(:unauthorized)
    end

    it "writes an audit entry and drops the connector from the owner list" do
      owner = create(:user)
      create(:organization_membership, user: owner, organization: organization, role: "owner")

      expect { disconnect }.to change { OrganizationAuditLog.where(action: "aixle_flow_disconnected_by_partner").count }.by(1)

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors", user: owner, organization: organization
      expect(json_data.map { |c| c[:id] }).not_to include(connector.id)
    end

    it "allows a new claim for the same company afterwards" do
      disconnect
      deployment = FlowDeployment.find(connector.config["flow_deployment_id"]) rescue create(:flow_deployment, id: connector.config["flow_deployment_id"])
      code = FlowPairingCode.issue!(organization: organization, user: create(:user)).last

      result = AixleFlow::ClaimConnection.call(
        deployment: deployment, code: code,
        company: { id: connector.config["flow_company_id"], name: "Acme" }
      )

      expect(result).to be_success
      expect(result.connector.id).not_to eq(connector.id)
    end
  end

  describe "disabling the deployment that paired the connection" do
    let(:owner) { create(:user) }
    let(:deployment_and_secret) { FlowDeployment.register!(name: "Hosted Flow", kind: "hosted") }
    let(:deployment) { deployment_and_secret.first }
    let(:deployment_secret) { deployment_and_secret.last }

    def basic(id, raw)
      ActionController::HttpAuthentication::Basic.encode_credentials(id, raw)
    end

    def claim_connection(code)
      post "/partner/v1/connections/claim",
        params: { code: code, company: { id: "company-disable", name: "Acme Flow" } }.to_json,
        headers: { "Authorization" => basic(deployment.id, deployment_secret), "Content-Type" => "application/json" }
    end

    it "blocks new claims but keeps an already paired connection working (PRD US 47 default)" do
      active = create(:project, organization: organization, name: "Alpha")
      claim_connection(FlowPairingCode.issue!(organization: organization, user: owner).last)
      expect(response).to have_http_status(:created)
      connection_secret = response_json["secret"]

      deployment.disable!

      projects(connection_secret)
      expect(response).to have_http_status(:ok)
      expect(response_json).to eq("projects" => [ { "id" => active.id, "name" => "Alpha" } ])

      rotate(connection_secret)
      expect(response).to have_http_status(:ok)
      expect(response_json["secret"]).to be_present

      claim_connection(FlowPairingCode.issue!(organization: organization, user: owner).last)
      expect(response).to have_http_status(:unauthorized)
    end
  end
end
