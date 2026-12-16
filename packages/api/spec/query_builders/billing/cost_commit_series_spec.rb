# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::CostCommitSeries do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:project) { create(:project, organization: organization) }
  let(:today) { Date.current }

  before { create(:organization_membership, user: user, organization: organization) }

  def commit(day:, user: nil, project: nil)
    create(:tool_event, :commit, organization: organization, user: user, project: project,
                                 occurred_at: day.to_time(:utc) + 12.hours)
  end

  def usage_event(day:, cost:, user: nil, project: nil, tool_name: "anthropic_api")
    create(:tool_event, organization: organization, user: user, project: project,
                        tool_name: tool_name, event_type: "completion", model: "claude-3-5-sonnet",
                        cost_usd: cost, occurred_at: day.to_time(:utc) + 12.hours)
  end

  def pr(day:, user: nil, project: nil)
    create(:tool_event, :review, organization: organization, user: user, project: project,
                                 occurred_at: day.to_time(:utc) + 12.hours)
  end

  def commit_with_lines(day:, additions:, deletions:, partial: false, user: nil, project: nil)
    create(:tool_event, :commit, organization: organization, user: user, project: project,
                                 occurred_at: day.to_time(:utc) + 12.hours,
                                 metadata: { "sha" => SecureRandom.hex(20),
                                             "git_author_email" => "a@example.com",
                                             "additions" => additions, "deletions" => deletions,
                                             "lines_partial" => partial })
  end

  subject(:result) do
    described_class.new(organization: organization, start_date: today - 3, end_date: today).call
  end

  describe "date spine" do
    it "returns one dense row per day in the range, zero-filled and sorted" do
      expect(result[:data].map { |r| r[:date] }).to eq([ (today - 3), (today - 2), (today - 1), today ].map(&:iso8601))
      expect(result[:data]).to all(include(cost_usd: 0.0, commit_count: 0, pr_count: 0,
                                           line_count: 0, line_partial: false))
    end
  end

  describe "pull-request + changed-line day series" do
    before do
      pr(day: today, user: user, project: project)
      pr(day: today, user: user, project: project)
      pr(day: today - 2, user: user, project: project)
      commit_with_lines(day: today, additions: 30, deletions: 10, user: user, project: project)
      commit_with_lines(day: today - 2, additions: 5, deletions: 0, partial: true,
                        user: user, project: project)
    end

    it "aligns pr_count and line_count on the shared spine with raw values" do
      by_date = result[:data].index_by { |r| r[:date] }
      expect(by_date[today.iso8601]).to include(pr_count: 2, line_count: 40)
      expect(by_date[(today - 2).iso8601]).to include(pr_count: 1, line_count: 5)
      expect(by_date[(today - 1).iso8601]).to include(pr_count: 0, line_count: 0)
    end

    it "flags a day as partial when any commit exceeded the stats budget" do
      by_date = result[:data].index_by { |r| r[:date] }
      expect(by_date[(today - 2).iso8601]).to include(line_partial: true)
      expect(by_date[today.iso8601]).to include(line_partial: false)
    end

    it "computes a 0–100 index per series against its own max" do
      by_date = result[:data].index_by { |r| r[:date] }
      # pr max = 2 (today); line max = 40 (today).
      expect(by_date[today.iso8601]).to include(pr_index: 100.0, line_index: 100.0)
      expect(by_date[(today - 2).iso8601]).to include(pr_index: 50.0)
      expect(result[:data].map { |r| r[:pr_index] }).to all(be_between(0, 100))
      expect(result[:data].map { |r| r[:line_index] }).to all(be_between(0, 100))
    end
  end

  describe "org-wide (no filter)" do
    before do
      create(:billing_line_item, :usage, organization: organization, cost_usd: 10.0,
                                         period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, cost_usd: 5.0,
                                         period_start: today - 2, period_end: today - 2)
      commit(day: today, user: user, project: project)
      commit(day: today, user: user, project: project)
      commit(day: today - 2, user: user, project: project)
    end

    it "uses billing_line_items as the cost source" do
      expect(result[:cost_source]).to eq("billing_line_items")
    end

    it "aligns cost and commits on the shared spine with raw values" do
      by_date = result[:data].index_by { |r| r[:date] }
      expect(by_date[today.iso8601]).to include(cost_usd: 10.0, commit_count: 2)
      expect(by_date[(today - 2).iso8601]).to include(cost_usd: 5.0, commit_count: 1)
      expect(by_date[(today - 1).iso8601]).to include(cost_usd: 0.0, commit_count: 0)
    end

    it "computes a 0–100 index per series against its own max" do
      by_date = result[:data].index_by { |r| r[:date] }
      # cost max = 10 (today); commit max = 2 (today).
      expect(by_date[today.iso8601]).to include(cost_index: 100.0, commit_index: 100.0)
      expect(by_date[(today - 2).iso8601]).to include(cost_index: 50.0, commit_index: 50.0)
      expect(result[:data].map { |r| r[:cost_index] }).to all(be_between(0, 100))
      expect(result[:data].map { |r| r[:commit_index] }).to all(be_between(0, 100))
    end
  end

  describe "Kiro spend (FLOW-53)" do
    it "includes projected Kiro derived usage in the cost series" do
      create(:billing_line_item, :usage, organization: organization, provider: "kiro", model: "auto",
                                         cost_usd: 0.0316, cost_source: "derived",
                                         period_start: today, period_end: today)

      expect(result[:data].find { |r| r[:date] == today.iso8601 }[:cost_usd]).to eq(0.0316)
    end
  end

  describe "commit-cost guard" do
    it "never lets commit rows (cost 0) contribute to the cost series" do
      commit(day: today, user: user, project: project) # cost_usd 0
      # No billing rows and no usage events → cost stays entirely zero despite commits.
      expect(result[:data].sum { |r| r[:cost_usd] }).to eq(0.0)
      expect(result[:data].find { |r| r[:date] == today.iso8601 }[:commit_count]).to eq(1)
    end
  end

  describe "project filter (hybrid cost source)" do
    subject(:scoped) do
      described_class.new(organization: organization, start_date: today - 3, end_date: today,
                          project_id: project.id).call
    end

    it "prefers billing_line_items when the project has attributed billing rows" do
      create(:billing_line_item, :usage, organization: organization, project: project,
                                         cost_usd: 8.0, period_start: today, period_end: today)
      commit(day: today, user: user, project: project)

      expect(scoped[:cost_source]).to eq("billing_line_items")
      expect(scoped[:data].find { |r| r[:date] == today.iso8601 }).to include(cost_usd: 8.0, commit_count: 1)
    end

    it "falls back to tool_events.cost_usd when the project has no billing rows" do
      usage_event(day: today, cost: 3.5, user: user, project: project)
      commit(day: today, user: user, project: project)

      expect(scoped[:cost_source]).to eq("tool_events")
      expect(scoped[:data].find { |r| r[:date] == today.iso8601 }).to include(cost_usd: 3.5, commit_count: 1)
    end
  end

  describe "user filter (hybrid cost source)" do
    subject(:scoped) do
      described_class.new(organization: organization, start_date: today - 3, end_date: today,
                          user_id: user.id).call
    end

    it "falls back to tool_events per-user when no billing rows exist" do
      usage_event(day: today, cost: 2.0, user: user, project: project)
      commit(day: today, user: user, project: project)

      expect(scoped[:cost_source]).to eq("tool_events")
      expect(scoped[:data].find { |r| r[:date] == today.iso8601 }).to include(cost_usd: 2.0, commit_count: 1)
    end
  end

  describe "project + user filter" do
    let(:other_user) { create(:user) }
    let(:other_project) { create(:project, organization: organization) }

    def scoped_for(user_id)
      described_class.new(organization: organization, start_date: today - 3, end_date: today,
                          project_id: project.id, user_id: user_id).call
    end

    before do
      create(:billing_line_item, :usage, organization: organization, project: project, user: user,
                                         cost_usd: 10.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, project: project, user: other_user,
                                         cost_usd: 4.0, period_start: today, period_end: today)
      create(:billing_line_item, :usage, organization: organization, project: other_project, user: other_user,
                                         cost_usd: 7.0, period_start: today, period_end: today)
    end

    it "narrows to the user's spend inside the project" do
      expect(scoped_for(user.id)[:data].sum { |r| r[:cost_usd] }).to eq(10.0)
      expect(scoped_for(other_user.id)[:data].sum { |r| r[:cost_usd] }).to eq(4.0)
    end

    it "never widens to the user's spend in another project" do
      stranger = create(:user)
      create(:billing_line_item, :usage, organization: organization, project: other_project, user: stranger,
                                         cost_usd: 9.0, period_start: today, period_end: today)

      expect(scoped_for(stranger.id)[:data].sum { |r| r[:cost_usd] }).to eq(0.0)
    end
  end

  describe "empty range" do
    it "returns a zero-filled spine with all indices at 0" do
      expect(result[:data]).to all(include(cost_index: 0.0, commit_index: 0.0))
      expect(result[:cost_source]).to eq("billing_line_items")
    end
  end
end
