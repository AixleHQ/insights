# frozen_string_literal: true

require "rails_helper"

RSpec.describe ScmLineStatsBackfillAllJob, type: :job do
  include ActiveJob::TestHelper

  around do |example|
    adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    example.run
    ActiveJob::Base.queue_adapter = adapter
  end

  describe "#perform" do
    it "enqueues a line-stats backfill for each org with an active source-control connector" do
      github = create(:organization_connector, :github, status: "connected")

      expect {
        described_class.new.perform
      }.to have_enqueued_job(ScmLineStatsBackfillJob).with(github.organization_id, max_repos: described_class::MAX_REPOS_PER_RUN)
    end

    it "enqueues a single backfill per org even with multiple source-control connectors" do
      org = create(:organization)
      create(:organization_connector, :github, organization: org, status: "connected")
      create(:organization_connector, :gitlab, organization: org, status: "connected")

      expect {
        described_class.new.perform
      }.to have_enqueued_job(ScmLineStatsBackfillJob).exactly(:once)
    end

    it "ignores non source-control and disconnected connectors" do
      create(:organization_connector, :anthropic, status: "connected")
      create(:organization_connector, :github, status: "disconnected")

      expect {
        described_class.new.perform
      }.not_to have_enqueued_job(ScmLineStatsBackfillJob)
    end

    it "runs on the repo_activity queue" do
      expect(described_class.new.queue_name).to eq("repo_activity")
    end
  end
end
