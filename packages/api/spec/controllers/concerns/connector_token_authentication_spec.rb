# frozen_string_literal: true

require "rails_helper"

RSpec.describe ConnectorTokenAuthentication, type: :controller do
  controller(ActionController::API) do
    include ConnectorTokenAuthentication

    def index
      render json: {
        connector_id: @connector.id,
        organization_id: @organization.id,
        user_id: @ingest_user&.id,
        project_ids: accessible_projects.pluck(:id).sort
      }
    end

    def resource_attribute_user_id
      request.headers["X-Test-Resource-User-Id"].presence
    end
  end

  let(:organization) { create(:organization) }
  let!(:connector) { create(:organization_connector, :otel, organization: organization) }
  let(:token) { connector.plaintext_token }
  let(:member) { create(:user) }

  before do
    routes.draw { get "index" => "anonymous#index" }
    create(:organization_membership, user: member, organization: organization)
  end

  def authenticate(bearer: token, headers: {})
    request.headers["Authorization"] = "Bearer #{bearer}" if bearer
    headers.each { |key, value| request.headers[key] = value }
    get :index
  end

  describe "token authentication" do
    it "accepts a valid connector token and exposes the connector and organization" do
      authenticate

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["connector_id"]).to eq(connector.id)
      expect(body["organization_id"]).to eq(organization.id)
    end

    it "rejects an unknown token" do
      authenticate(bearer: "aixle_otel_#{SecureRandom.hex(32)}")

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a missing Authorization header" do
      authenticate(bearer: nil)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a non-Bearer scheme" do
      request.headers["Authorization"] = "Basic #{token}"
      get :index

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a personal UserToolAccount token — the OTLP channel no longer accepts one" do
      membership = create(:organization_membership, organization: organization)
      account = create(:user_tool_account, organization_membership: membership, tool_name: "otel")

      authenticate(bearer: account.plaintext_token)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a disconnected connector's token" do
      connector.mark_disconnected!

      authenticate

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a token belonging to an inactive organization" do
      organization.update!(is_active: false)

      authenticate

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "user resolution" do
    it "resolves the user from X-Aixle-Insights-User-Id" do
      authenticate(headers: { "X-Aixle-Insights-User-Id" => member.id })

      expect(response.parsed_body["user_id"]).to eq(member.id)
    end

    it "falls back to the OTLP resource attribute when the header is absent" do
      authenticate(headers: { "X-Test-Resource-User-Id" => member.id })

      expect(response.parsed_body["user_id"]).to eq(member.id)
    end

    it "prefers the header over the resource attribute" do
      other = create(:user)
      create(:organization_membership, user: other, organization: organization)

      authenticate(headers: {
        "X-Aixle-Insights-User-Id" => member.id,
        "X-Test-Resource-User-Id" => other.id
      })

      expect(response.parsed_body["user_id"]).to eq(member.id)
    end

    it "leaves the request unattributed when no user is supplied" do
      authenticate

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to be_nil
    end

    it "leaves the request unattributed and logs when the id is malformed" do
      allow(Rails.logger).to receive(:info)

      authenticate(headers: { "X-Aixle-Insights-User-Id" => "not-a-uuid" })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to be_nil
      expect(Rails.logger).to have_received(:info).with(/event=user_unresolved reason=malformed/)
    end

    it "leaves the request unattributed when the user belongs to another organization" do
      allow(Rails.logger).to receive(:info)
      outsider = create(:user)
      create(:organization_membership, user: outsider, organization: create(:organization))

      authenticate(headers: { "X-Aixle-Insights-User-Id" => outsider.id })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to be_nil
      expect(Rails.logger).to have_received(:info).with(/event=user_unresolved reason=not_a_member/)
    end

    it "leaves the request unattributed for a syntactically valid but unknown UUID" do
      authenticate(headers: { "X-Aixle-Insights-User-Id" => SecureRandom.uuid })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["user_id"]).to be_nil
    end
  end

  describe "#accessible_projects" do
    let!(:org_project) { create(:project, organization: organization) }
    let!(:personal_project) { create(:project, :personal, owner: member) }
    let!(:other_org_project) { create(:project, organization: create(:organization)) }

    it "covers org projects and the identified user's personal projects" do
      authenticate(headers: { "X-Aixle-Insights-User-Id" => member.id })

      expect(response.parsed_body["project_ids"]).to eq([ org_project.id, personal_project.id ].sort)
    end

    it "covers only org projects when the user is unknown" do
      authenticate

      expect(response.parsed_body["project_ids"]).to eq([ org_project.id ])
    end

    it "never covers another organization's projects" do
      authenticate(headers: { "X-Aixle-Insights-User-Id" => member.id })

      expect(response.parsed_body["project_ids"]).not_to include(other_org_project.id)
    end
  end
end
