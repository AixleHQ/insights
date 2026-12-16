# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Events attribution_status/run_attribution", type: :request do
  let(:owner) { create(:user) }
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:owner_membership) { create(:organization_membership, user: owner, organization: organization, role: "owner") }
  let!(:member_membership) { create(:organization_membership, user: member, organization: organization, role: "member") }

  let(:status_path) { "/api/v1/organizations/#{organization.id}/events/attribution_status" }
  let(:run_path) { "/api/v1/organizations/#{organization.id}/events/run_attribution" }

  before { allow(AttributionJob).to receive(:perform_async) }

  describe "GET attribution_status" do
    it "reports idle with no timestamps before the first run" do
      authenticated_get status_path, user: owner, organization: organization

      expect_success
      expect(json_data).to include(status: "idle", started_at: nil, finished_at: nil, last_result: nil)
    end

    it "reports the last finished run and its result" do
      organization.update_columns(attribution_started_at: 10.minutes.ago, attribution_finished_at: 9.minutes.ago,
                                  attribution_last_result: { correlated: 4, failed: 2, projects_correlated: 1, error: nil })

      authenticated_get status_path, user: owner, organization: organization

      expect(json_data[:status]).to eq("idle")
      expect(json_data[:finished_at]).to be_present
      expect(json_data[:last_result]).to include(correlated: 4, failed: 2, projects_correlated: 1)
    end

    it "returns 403 for a plain member" do
      authenticated_get status_path, user: member, organization: organization

      expect_forbidden
    end
  end

  describe "POST run_attribution" do
    it "enqueues the job for this organization and reports it queued" do
      authenticated_post run_path, user: owner, organization: organization

      expect(response).to have_http_status(:accepted)
      expect(AttributionJob).to have_received(:perform_async).with(organization.id)
      expect(json_data[:status]).to eq("queued")
      expect(organization.reload.attribution_requested_at).to be_within(5.seconds).of(Time.current)
    end

    it "refuses with 409 while a run is in progress" do
      organization.update_columns(attribution_started_at: 1.minute.ago, attribution_finished_at: nil)

      authenticated_post run_path, user: owner, organization: organization

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["code"]).to eq("attribution_in_progress")
      expect(AttributionJob).not_to have_received(:perform_async)
    end

    it "refuses with 429 and Retry-After within the cooldown after a finished run" do
      organization.update_columns(attribution_requested_at: 20.seconds.ago, attribution_started_at: 15.seconds.ago,
                                  attribution_finished_at: 10.seconds.ago)

      authenticated_post run_path, user: owner, organization: organization

      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body["code"]).to eq("attribution_cooldown")
      expect(response.headers["Retry-After"].to_i).to be_between(1, 60)
      expect(AttributionJob).not_to have_received(:perform_async)
    end

    it "accepts a new run once a stuck one is older than an hour" do
      organization.update_columns(attribution_requested_at: 2.hours.ago, attribution_started_at: 2.hours.ago,
                                  attribution_finished_at: nil)

      authenticated_post run_path, user: owner, organization: organization

      expect(response).to have_http_status(:accepted)
    end

    it "returns 403 for a plain member" do
      authenticated_post run_path, user: member, organization: organization

      expect_forbidden
      expect(AttributionJob).not_to have_received(:perform_async)
    end
  end
end
