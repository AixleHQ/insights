# frozen_string_literal: true

require "rails_helper"

# Project-scope gate on the billing endpoints: org owners pass org-wide, a project owner passes
# only with the ?project_id they own, everyone else gets 403.
RSpec.describe "Api::V1::Billing project-scope gate", type: :request do
  gated_actions = %w[
    summary trend by_model by_provider cost_commit_series
    by_user by_project reconciliation health coverage_by_connector
  ]

  let(:organization) { create(:organization) }
  let(:org_owner) { create(:user) }
  let(:project_owner) { create(:user) }
  let(:project_member) { create(:user) }
  let(:project_viewer) { create(:user) }
  let(:plain_member) { create(:user) }
  let!(:project_a) { create(:project, organization: organization) }
  let!(:project_b) { create(:project, organization: organization) }
  let(:today) { Date.current }
  let(:base_path) { "/api/v1/organizations/#{organization.id}/billing" }

  before do
    create(:organization_membership, user: org_owner, organization: organization, role: "owner")
    [ project_owner, project_member, project_viewer, plain_member ].each do |u|
      create(:organization_membership, user: u, organization: organization, role: "member")
    end
    create(:project_membership, :owner, user: project_owner, project: project_a)
    create(:project_membership, user: project_member, project: project_a)
    create(:project_membership, :viewer, user: project_viewer, project: project_a)
    create(:project_membership, :owner, user: org_owner, project: project_b)

    create(:billing_line_item, :usage, organization: organization, project: project_a, user: project_owner,
                                       cost_usd: 10.0, cost_source: "derived", period_start: today, period_end: today)
    create(:billing_line_item, :usage, organization: organization, project: project_b, user: org_owner,
                                       cost_usd: 7.0, cost_source: "derived", period_start: today, period_end: today)
  end

  def get_billing(action, user, params = {})
    authenticated_get "#{base_path}/#{action}", user: user, organization: organization, params: params
  end

  describe "project owner with an owned project_id" do
    gated_actions.each do |action|
      it "is allowed on #{action}" do
        get_billing(action, project_owner, project_id: project_a.id)

        expect_success
      end
    end

    it "sees only the project's totals on summary" do
      get_billing("summary", project_owner, project_id: project_a.id)

      expect(json_response[:total_cost_usd]).to eq(10.0)
    end

    it "scopes by_user to the project (other project's user row absent, total 10.0)" do
      get_billing("by_user", project_owner, project_id: project_a.id)

      rows = json_response[:data]
      expect(rows.map { |r| r[:user_id] }).not_to include(org_owner.id)
      expect(rows.sum { |r| r[:cost_usd] }).to eq(10.0)
    end

    it "scopes reconciliation to the project's 10.0 derived cost, not 17.0" do
      get_billing("reconciliation", project_owner, project_id: project_a.id)

      expect(json_response[:data].sum { |r| r[:derived_cost_usd] }).to eq(10.0)
    end

    it "scopes coverage_by_connector totals to the project (10.0, excluding 7.0)" do
      get_billing("coverage_by_connector", project_owner, project_id: project_a.id)

      expect(json_response[:data].sum { |r| r[:cost_usd] }).to eq(10.0)
    end

    it "scopes trend, by_model and by_provider totals to the project" do
      get_billing("trend", project_owner, project_id: project_a.id)
      expect(json_response[:data].sum { |r| r[:cost_usd] }).to eq(10.0)

      get_billing("by_model", project_owner, project_id: project_a.id)
      expect(json_response[:data].sum { |r| r[:cost_usd] }).to eq(10.0)

      get_billing("by_provider", project_owner, project_id: project_a.id)
      expect(json_response[:data].sum { |r| r[:cost_usd] }).to eq(10.0)
    end

    it "gets a single row from by_project" do
      get_billing("by_project", project_owner, project_id: project_a.id)

      expect(json_response[:data].map { |r| r[:project_id] }).to eq([ project_a.id ])
    end

    it "gets project-scoped reconciliation and empty anomalies/checks from health" do
      create(:billing_anomaly, organization: organization, kind: "orphan_user", scope_type: "user",
                               scope_id: SecureRandom.uuid, severity: "warn")

      get_billing("health", project_owner, project_id: project_a.id)

      expect_success
      expect(json_response[:reconciliation]).to be_an(Array)
      expect(json_response[:anomalies]).to eq([])
      expect(json_response[:checks]).to eq([])
    end

    %w[by_project by_user reconciliation coverage_by_connector].each do |action|
      it "gets 200 with empty data from #{action} for a project with no usage rows" do
        empty = create(:project, organization: organization)
        create(:project_membership, :owner, user: project_owner, project: empty)

        get_billing(action, project_owner, project_id: empty.id)

        expect_success
        expect(json_response[:data]).to eq([])
      end
    end

    it "is re-evaluated per request: demoted owner gets 403 next call" do
      get_billing("summary", project_owner, project_id: project_a.id)
      expect_success

      # The model refuses to demote the last owner, so keep another owner on the project.
      create(:project_membership, :owner, user: org_owner, project: project_a)
      ProjectMembership.find_by!(user: project_owner, project: project_a).update!(role: "member")
      get_billing("summary", project_owner, project_id: project_a.id)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "denied callers" do
    gated_actions.each do |action|
      it "forbids a project owner on #{action} for a project they do not own" do
        get_billing(action, project_owner, project_id: project_b.id)

        expect(response).to have_http_status(:forbidden)
      end

      it "forbids a project owner on #{action} without project_id" do
        get_billing(action, project_owner)

        expect(response).to have_http_status(:forbidden)
      end

      it "forbids a project owner on #{action} with project_id=none" do
        get_billing(action, project_owner, project_id: "none")

        expect(response).to have_http_status(:forbidden)
      end

      it "forbids a project member on #{action} with their project_id" do
        get_billing(action, project_member, project_id: project_a.id)

        expect(response).to have_http_status(:forbidden)
      end

      it "forbids a project viewer on #{action} with their project_id" do
        get_billing(action, project_viewer, project_id: project_a.id)

        expect(response).to have_http_status(:forbidden)
      end

      it "forbids a plain org member on #{action}" do
        get_billing(action, plain_member)

        expect(response).to have_http_status(:forbidden)
      end
    end

    it "forbids (never 404/500) a non-owner for nonexistent, malformed and foreign project ids" do
      foreign = create(:project)
      [ SecureRandom.uuid, "not-a-uuid", foreign.id ].each do |pid|
        get_billing("summary", project_owner, project_id: pid)

        expect(response).to have_http_status(:forbidden)
      end
    end

    it "forbids a non-owner for a personal project" do
      personal = create(:project, :personal)

      get_billing("summary", project_owner, project_id: personal.id)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "org owner" do
    gated_actions.each do |action|
      it "is allowed on #{action} org-wide" do
        get_billing(action, org_owner)

        expect_success
      end
    end

    it "sees org-wide totals without project_id and project totals with it" do
      get_billing("summary", org_owner)
      expect(json_response[:total_cost_usd]).to eq(17.0)

      get_billing("summary", org_owner, project_id: project_a.id)
      expect(json_response[:total_cost_usd]).to eq(10.0)
    end

    it "is unchanged with project_id=none (200)" do
      get_billing("summary", org_owner, project_id: "none")

      expect_success
    end

    it "gets 200 with empty data for an unknown project_id" do
      get_billing("by_project", org_owner, project_id: SecureRandom.uuid)

      expect_success
      expect(json_response[:data]).to eq([])
    end

    it "still gets org anomalies on health org-wide" do
      create(:billing_anomaly, organization: organization, kind: "orphan_user", scope_type: "user",
                               scope_id: SecureRandom.uuid, severity: "warn")

      get_billing("health", org_owner)

      expect(json_response[:anomalies].map { |a| a[:kind] }).to include("orphan_user")
    end
  end

  describe "ungated billing endpoints keep org_billing?" do
    %w[commits commits_by_project commits_by_user].each do |action|
      it "forbids a project owner on #{action} even with their project_id" do
        get_billing(action, project_owner, project_id: project_a.id)

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "cost_commit_series user filter" do
    def series_total
      json_response[:data].sum { |r| r[:cost_usd] }
    end

    it "narrows to the user inside the project" do
      get_billing("cost_commit_series", project_owner, project_id: project_a.id, user_id: project_owner.id)

      expect_success
      expect(series_total).to eq(10.0)
    end

    it "never widens beyond the project for a user whose spend is in another project" do
      get_billing("cost_commit_series", project_owner, project_id: project_a.id, user_id: org_owner.id)

      expect_success
      expect(series_total).to eq(0.0)
    end
  end
end
