# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin Flow deployments", type: :request do
  let(:global_admin) { create(:user, :global_admin) }
  let(:current) { global_admin }

  before do
    allow_any_instance_of(Admin::ApplicationController).to receive(:current_admin_user).and_return(current)
  end

  describe "POST /admin/flow_deployments" do
    it "creates a deployment and shows the raw secret once on the next page" do
      expect {
        post admin_flow_deployments_path, params: { flow_deployment: { name: "Hosted Flow", kind: "hosted" } }
      }.to change(FlowDeployment, :count).by(1)

      deployment = FlowDeployment.last
      expect(response).to redirect_to(admin_flow_deployment_path(deployment))

      follow_redirect!
      secret = response.body[%r{<code>([^<]+)</code>}, 1]
      expect(secret).to be_present
      expect(deployment.secret_hash).to eq(FlowDeployment.hash_secret(secret))

      get admin_flow_deployment_path(deployment)
      expect(response.body).not_to include(secret)
      expect(response.body).not_to include(deployment.secret_hash)
    end

    it "never shows the secret or its hash on the index" do
      deployment, secret = FlowDeployment.register!(name: "Hosted Flow", kind: "hosted")

      get admin_flow_deployments_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(deployment.name)
      expect(response.body).not_to include(secret)
      expect(response.body).not_to include(deployment.secret_hash)
    end

    it "re-renders the form for invalid input" do
      expect {
        post admin_flow_deployments_path, params: { flow_deployment: { name: "", kind: "hosted" } }
      }.not_to change(FlowDeployment, :count)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it "writes an admin audit entry without the secret" do
      expect {
        post admin_flow_deployments_path, params: { flow_deployment: { name: "Hosted Flow", kind: "self_hosted" } }
      }.to change { AdminAuditLog.where(action: "create", resource_type: "FlowDeployment").count }.by(1)

      log = AdminAuditLog.where(action: "create", resource_type: "FlowDeployment").last
      expect(log.resource_id).to eq(FlowDeployment.last.id)
      expect(log.tracked_changes.to_s).not_to include(FlowDeployment.last.secret_hash)
    end
  end

  describe "POST /admin/flow_deployments/:id/rotate_secret" do
    let!(:registered) { FlowDeployment.register!(name: "Hosted Flow", kind: "hosted") }
    let(:deployment) { registered.first }
    let(:old_secret) { registered.last }

    it "shows the new secret once and keeps the old one valid for 24 hours" do
      post admin_rotate_secret_flow_deployment_path(deployment)
      expect(response).to redirect_to(admin_flow_deployment_path(deployment))

      follow_redirect!
      new_secret = response.body[%r{<code>([^<]+)</code>}, 1]
      expect(new_secret).to be_present
      expect(new_secret).not_to eq(old_secret)

      deployment.reload
      expect(FlowDeployment.authenticate(deployment.id, new_secret)).to eq(deployment)
      expect(FlowDeployment.authenticate(deployment.id, old_secret)).to eq(deployment)

      get admin_flow_deployment_path(deployment)
      expect(response.body).not_to include(new_secret)
    end

    it "writes an admin audit entry" do
      expect {
        post admin_rotate_secret_flow_deployment_path(deployment)
      }.to change { AdminAuditLog.where(action: "rotate_secret", resource_id: deployment.id).count }.by(1)
    end
  end

  describe "POST /admin/flow_deployments/:id/disable and enable" do
    let!(:registered) { FlowDeployment.register!(name: "Hosted Flow", kind: "hosted") }
    let(:deployment) { registered.first }
    let(:secret) { registered.last }

    it "disables then enables the deployment, auditing both" do
      expect {
        post admin_disable_flow_deployment_path(deployment)
      }.to change { AdminAuditLog.where(action: "disable", resource_id: deployment.id).count }.by(1)
      expect(deployment.reload).to be_disabled
      expect(FlowDeployment.authenticate(deployment.id, secret)).to be_nil

      expect {
        post admin_enable_flow_deployment_path(deployment)
      }.to change { AdminAuditLog.where(action: "enable", resource_id: deployment.id).count }.by(1)
      expect(deployment.reload).not_to be_disabled
      expect(FlowDeployment.authenticate(deployment.id, secret)).to eq(deployment)
    end
  end

  describe "sidebar link" do
    let(:link_selector) { "a[href='#{admin_flow_deployments_path}']" }
    let(:link) { response.parsed_body.at_css(link_selector) }

    it "is listed under Integrations and highlighted on the index" do
      get admin_flow_deployments_path

      expect(link.text.strip).to eq("Flow Deployments")
      expect(link["class"].split).to include("bg-zinc-800")
    end

    it "is highlighted on a deployment's show page" do
      deployment = create(:flow_deployment)

      get admin_flow_deployment_path(deployment)

      expect(link.text.strip).to eq("Flow Deployments")
      expect(link["class"].split).to include("bg-zinc-800")
    end

    it "is not highlighted on other admin pages" do
      get admin_users_path

      expect(link.text.strip).to eq("Flow Deployments")
      expect(link["class"].split).to include("text-zinc-400")
      expect(link["class"].split).not_to include("bg-zinc-800")
    end
  end

  context "when the user is not a global admin" do
    let(:current) { create(:user) }

    it "redirects every action to login" do
      deployment = create(:flow_deployment)

      get admin_flow_deployments_path
      expect(response).to have_http_status(:redirect)
      expect(response.location).to include("login")

      post admin_flow_deployments_path, params: { flow_deployment: { name: "x", kind: "hosted" } }
      expect(response).to have_http_status(:redirect)
      expect(FlowDeployment.count).to eq(1)

      post admin_rotate_secret_flow_deployment_path(deployment)
      expect(response).to have_http_status(:redirect)
      expect(deployment.reload.previous_secret_hash).to be_nil
    end
  end
end
