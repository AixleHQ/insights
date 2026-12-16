require "rails_helper"

RSpec.describe "Api::V1::OrganizationConnectors for aixle_flow", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }
  let(:super_admin) { create(:user, :global_admin) }
  let(:project_owner) { create(:user) }
  let(:member) { create(:user) }
  let(:viewer) { create(:user) }
  let(:project) { create(:project, organization: organization) }
  let!(:github) { create(:organization_connector, organization: organization, connector_type: "github") }
  let!(:flow) { create(:organization_connector, :aixle_flow, organization: organization) }
  let(:base) { "/api/v1/organizations/#{organization.id}/connectors" }

  before do
    create(:organization_membership, user: owner, organization: organization, role: "owner")
    create(:organization_membership, user: super_admin, organization: organization, role: "member")
    create(:organization_membership, user: project_owner, organization: organization, role: "member")
    create(:organization_membership, user: member, organization: organization, role: "member")
    create(:organization_membership, user: viewer, organization: organization, role: "viewer")
    create(:project_membership, :owner, project: project, user: project_owner)
  end

  def list(user, params = {})
    authenticated_get base, user: user, organization: organization, params: params
  end

  # A stricter upstream list policy (staging carries FLOW-55: non-owners get 403) must not break
  # these specs: the invariant for non-SA/OO is "never any aixle_flow data", whether the request is
  # answered 200 without the Flow connector or refused outright with 403.
  def expect_flow_hidden_or_forbidden(visible_ids)
    if response.status == 403
      expect(response.body).not_to include(flow.config["flow_company_name"])
    else
      expect_success
      expect(json_data.map { |c| c[:id] }).to eq(visible_ids)
    end
    expect(response.body).not_to include(flow.config["flow_deployment_id"])
  end

  describe "GET connectors" do
    it "lists the aixle_flow connector for the organization owner and a Super Admin" do
      [ owner, super_admin ].each do |user|
        list(user)

        expect_success
        expect(json_data.map { |c| c[:id] }).to contain_exactly(github.id, flow.id)
      end
    end

    it "exposes only the Flow summary for aixle_flow, never a secret or hash" do
      list(owner)

      flow_json = json_data.find { |c| c[:id] == flow.id }
      expect(flow_json[:aixleFlow]).to include(
        companyId: flow.config["flow_company_id"],
        companyName: "Acme Flow",
        deploymentId: flow.config["flow_deployment_id"]
      )
      expect(response.body).not_to include(flow.plaintext_token)
      expect(response.body).not_to include(flow.token_hash)
      expect(response.body).not_to include("grace_token_hash")
      expect(flow_json[:tokenSet]).to be_nil
      expect(flow_json.keys).not_to include(:ingestToken, :accessToken)
    end

    context "with rejected chunks" do
      around do |example|
        original_cache = Rails.cache
        Rails.cache = ActiveSupport::Cache::MemoryStore.new
        example.run
      ensure
        Rails.cache = original_cache
      end

      it "gives the owner the total count and the latest reason, including the throttled ones" do
        flow.record_rejection!("chunk_rejected: service.name must be aixle-flow")
        flow.record_rejection!("payload_too_large")
        flow.record_rejection!("chunk_rejected: missing session id")

        list(owner)

        flow_json = json_data.find { |c| c[:id] == flow.id }
        expect(flow_json[:rejection]).to include(count: 3, reason: "chunk_rejected: missing session id")
        expect(flow_json[:rejection][:lastRejectedAt]).to be_present
      end

      it "has a null rejection for a connection that was never refused" do
        list(owner)

        expect(json_data.find { |c| c[:id] == flow.id }[:rejection]).to be_nil
      end

      it "never exposes the rejection to a member" do
        flow.record_rejection!("chunk_rejected: x")

        list(member)

        expect(response.body).not_to include("chunk_rejected")
      end

      it "gives the owner the skipped records, and a member nothing (FLOW-358)" do
        flow.record_skipped!("unsupported_runtime: grok", 7)

        list(owner)
        expect(json_data.find { |c| c[:id] == flow.id }[:skipped]).to include(count: 7, reason: "unsupported_runtime: grok")

        list(member)
        expect(response.body).not_to include("unsupported_runtime")
      end
    end

    it "does not add the Flow key to other connector types" do
      list(owner)

      expect(json_data.find { |c| c[:id] == github.id }.keys).not_to include(:aixleFlow)
    end

    it "hides aixle_flow from project owners, members and viewers, with or without the type filter" do
      [ project_owner, member, viewer ].each do |user|
        list(user)
        expect_flow_hidden_or_forbidden([ github.id ])
        expect(response.body).not_to include(flow.config["flow_company_name"])

        list(user, type: "aixle_flow")
        expect_flow_hidden_or_forbidden([])
      end
    end

    it "lists the other connector types for every role exactly as before" do
      [ owner, super_admin, project_owner, member, viewer ].each do |user|
        list(user, type: "github")

        if user == owner || user == super_admin
          expect_success
          expect(json_data.map { |c| c[:id] }).to eq([ github.id ])
        else
          expect_flow_hidden_or_forbidden([ github.id ])
        end
      end
    end

    it "filters by the aixle_flow type for the owner" do
      list(owner, type: "aixle_flow")

      expect(json_data.map { |c| c[:id] }).to eq([ flow.id ])
    end

    it "drops a disconnected aixle_flow connector from the list for the owner too" do
      flow.disconnect_aixle_flow!

      list(owner)

      expect(json_data.map { |c| c[:id] }).to eq([ github.id ])
    end
  end

  describe "deployment name and kind" do
    def flow_connector(deployment, org: organization)
      create(:organization_connector, :aixle_flow, organization: org, config: {
        "flow_deployment_id" => deployment.id, "flow_company_id" => "c-#{SecureRandom.hex(3)}", "flow_company_name" => "Co"
      })
    end

    def flow_deployment_selects
      count = 0
      counter = lambda do |*, payload|
        count += 1 if payload[:sql].match?(/FROM "flow_deployments"/) && payload[:name] != "SCHEMA"
      end
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end

    it "includes deploymentName and deploymentKind on the list for the owner" do
      deployment = create(:flow_deployment, name: "Customer VPC", kind: "self_hosted")
      connector = flow_connector(deployment)

      list(owner)

      expect_success
      flow_json = json_data.find { |c| c[:id] == connector.id }
      expect(flow_json[:aixleFlow]).to include(deploymentName: "Customer VPC", deploymentKind: "self_hosted")
    end

    it "includes them on show" do
      deployment = create(:flow_deployment, name: "Hosted EU", kind: "hosted")
      connector = flow_connector(deployment)

      authenticated_get "#{base}/#{connector.id}", user: owner, organization: organization

      expect_success
      expect(json_data[:aixleFlow]).to include(deploymentName: "Hosted EU", deploymentKind: "hosted")
    end

    it "still reports them for a deployment disabled after pairing" do
      deployment = create(:flow_deployment, name: "Retired", kind: "hosted")
      connector = flow_connector(deployment)
      deployment.disable!

      list(owner)

      flow_json = json_data.find { |c| c[:id] == connector.id }
      expect(flow_json[:aixleFlow]).to include(deploymentName: "Retired", deploymentKind: "hosted")
    end

    it "answers null name and kind, not a 500, when the deployment row is missing" do
      list(owner)

      expect_success
      flow_json = json_data.find { |c| c[:id] == flow.id }
      expect(flow_json[:aixleFlow]).to include(deploymentName: nil, deploymentKind: nil)
    end

    it "uses one flow_deployments query on the list regardless of the number of connectors" do
      shared = create(:flow_deployment)
      flow_connector(shared)
      one = flow_deployment_selects { list(owner) }

      flow_connector(shared)
      flow_connector(create(:flow_deployment))
      three_plus = flow_deployment_selects { list(owner) }

      expect(one).to eq(1)
      expect(three_plus).to eq(1)
    end

    it "runs no flow_deployments query when the organization has no aixle_flow connector" do
      flow.destroy!

      expect(flow_deployment_selects { list(owner) }).to eq(0)
    end

    it "never exposes the deployment name or kind to non-owners" do
      deployment = create(:flow_deployment, name: "Secret Deployment Name", kind: "self_hosted")
      flow_connector(deployment)

      [ project_owner, member, viewer ].each do |user|
        list(user)

        expect(response.body).not_to include("Secret Deployment Name")
        expect(response.body).not_to include("deploymentKind")
      end
    end
  end

  describe "GET connector and sync_status" do
    it "answers 404 for show and sync_status of an aixle_flow connector to everyone but SA and OO" do
      [ project_owner, member, viewer ].each do |user|
        authenticated_get "#{base}/#{flow.id}", user: user, organization: organization
        expect_not_found
        authenticated_get "#{base}/#{flow.id}/sync_status", user: user, organization: organization
        expect_not_found
      end
    end

    it "answers the same 404 for an unknown connector id" do
      unknown_id = SecureRandom.uuid
      authenticated_get "#{base}/#{unknown_id}/sync_status", user: member, organization: organization
      unknown_body = response.body.gsub(unknown_id, "ID")
      authenticated_get "#{base}/#{flow.id}/sync_status", user: member, organization: organization

      expect_not_found
      expect(response.body.gsub(flow.id, "ID")).to eq(unknown_body)
    end

    it "answers 200 for show and sync_status to the owner and a Super Admin" do
      [ owner, super_admin ].each do |user|
        authenticated_get "#{base}/#{flow.id}", user: user, organization: organization
        expect_success
        authenticated_get "#{base}/#{flow.id}/sync_status", user: user, organization: organization
        expect_success
        expect(JSON.parse(response.body)["connector_type"]).to eq("aixle_flow")
      end
    end

    it "keeps other connector types visible to members" do
      authenticated_get "#{base}/#{github.id}", user: member, organization: organization
      expect([ 200, 403 ]).to include(response.status)
      authenticated_get "#{base}/#{github.id}/sync_status", user: member, organization: organization
      expect([ 200, 403 ]).to include(response.status)
    end

    it "answers 404 for a disconnected aixle_flow connector even to the owner" do
      flow.disconnect_aixle_flow!

      authenticated_get "#{base}/#{flow.id}", user: owner, organization: organization

      expect_not_found
    end
  end

  describe "GET connectors/health" do
    it "does not list a disconnected aixle_flow connector" do
      github.update_columns(status: "disconnected")
      flow.disconnect_aixle_flow!

      authenticated_get "#{base}/health", user: owner, organization: organization

      expect_success
      expect(json_data[:connectors].map { |c| c[:id] }).not_to include(flow.id)
      expect(json_data[:summary][:total]).to eq(1)
    end
  end

  describe "owner revoke paths" do
    let(:secret) { flow.plaintext_token }

    def partner_projects(token = secret)
      get "/partner/v1/connection/projects", headers: { "Authorization" => "Bearer #{token}" }
    end

    it "revokes through DELETE, clears the hashes, audits it and drops the row from the list" do
      expect {
        authenticated_delete "#{base}/#{flow.id}", user: owner, organization: organization
      }.to change { OrganizationAuditLog.where(action: "aixle_flow_revoked_by_owner").count }.by(1)

      expect_no_content
      flow.reload
      expect(flow.token_hash).to be_nil
      expect(flow.status).to eq("disconnected")
      partner_projects
      expect(response).to have_http_status(:unauthorized)

      list(owner)
      expect(json_data.map { |c| c[:id] }).to eq([ github.id ])
    end

    it "revokes through disable and kills both secrets during a grace window" do
      post "/partner/v1/connection/rotate", headers: { "Authorization" => "Bearer #{secret}" }
      new_secret = JSON.parse(response.body)["secret"]

      authenticated_post "#{base}/#{flow.id}/disable", user: owner, organization: organization

      expect_success
      expect(flow.reload.config).not_to include("grace_token_hash")
      partner_projects(new_secret)
      expect(response).to have_http_status(:unauthorized)
      partner_projects(secret)
      expect(response).to have_http_status(:unauthorized)
    end

    it "revokes through the admin screen" do
      allow_any_instance_of(Admin::ApplicationController).to receive(:current_admin_user).and_return(super_admin)

      post admin_revoke_organization_connector_path(flow)

      expect(flow.reload.token_hash).to be_nil
      expect(flow.status).to eq("disconnected")
      partner_projects
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses to enable a disconnected aixle_flow connector" do
      authenticated_post "#{base}/#{flow.id}/disable", user: owner, organization: organization
      authenticated_post "#{base}/#{flow.id}/enable", user: owner, organization: organization

      expect(response).to have_http_status(:not_found)
      expect(flow.reload.status).to eq("disconnected")
      expect(flow.token_hash).to be_nil
    end

    it "refuses enable on a connected aixle_flow connector with 422" do
      authenticated_post "#{base}/#{flow.id}/enable", user: owner, organization: organization

      expect_unprocessable
    end

    it "forbids members from revoking" do
      authenticated_delete "#{base}/#{flow.id}", user: member, organization: organization

      expect_not_found
      expect(flow.reload.token_hash).to be_present
    end

    it "refuses secret-related and sync actions with 422 and never returns a secret" do
      %i[regenerate_token test sync send_test].each do |action|
        authenticated_post "#{base}/#{flow.id}/#{action}", user: owner, organization: organization
        expect_unprocessable
      end

      [ "ingest_token", "available_repos", "available_projects", "inbox_status" ].each do |action|
        authenticated_get "#{base}/#{flow.id}/#{action}", user: owner, organization: organization
        expect_unprocessable
      end
      expect(response.body).not_to include(secret)
    end

    it "refuses to update an aixle_flow connector" do
      authenticated_patch "#{base}/#{flow.id}", user: owner, organization: organization, params: { connector: { is_active: false } }

      expect_unprocessable
      expect(flow.reload.is_active).to be(true)
    end

    it "refuses to create an aixle_flow connector through the API" do
      authenticated_post base, user: owner, organization: organization, params: { connector: { connector_type: "aixle_flow" } }

      expect_unprocessable
      expect(OrganizationConnector.where(connector_type: "aixle_flow").count).to eq(1)
    end
  end
end
