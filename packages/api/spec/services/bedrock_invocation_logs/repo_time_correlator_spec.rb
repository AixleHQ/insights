# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::RepoTimeCorrelator do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:project_a) { create(:project, organization: organization) }
  let(:project_b) { create(:project, organization: organization) }
  let(:occurred_at) { Time.zone.parse("2026-07-24 12:00:00 UTC") }

  def commit_event(project:, occurred_at:, tool_name: "github")
    create(:tool_event,
      organization: organization, user: user, project: project,
      tool_name: tool_name, event_type: "commit", occurred_at: occurred_at)
  end

  describe ".call" do
    it "assigns the single project a matching commit belongs to, with a confidence > 0" do
      commit_event(project: project_a, occurred_at: occurred_at - 30.minutes)

      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to eq(project_a.id)
      expect(result.confidence).to be > 0
      expect(result.confidence).to be <= 1.0
    end

    it "gives higher confidence to a closer-in-time commit" do
      commit_event(project: project_a, occurred_at: occurred_at - 5.minutes)
      near_result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      ToolEvent.destroy_all
      commit_event(project: project_a, occurred_at: occurred_at - 3.hours)
      far_result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(near_result.confidence).to be > far_result.confidence
    end

    it "leaves project_id nil (ambiguous) when commits span more than one project in the window" do
      commit_event(project: project_a, occurred_at: occurred_at - 10.minutes)
      commit_event(project: project_b, occurred_at: occurred_at + 10.minutes)

      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to be_nil
      expect(result.confidence).to eq(0.0)
    end

    it "leaves project_id nil when there are no commits in the window at all" do
      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to be_nil
      expect(result.confidence).to eq(0.0)
    end

    it "excludes a commit just outside the window boundary" do
      commit_event(project: project_a, occurred_at: occurred_at - described_class::WINDOW - 1.minute)

      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to be_nil
    end

    it "includes a commit exactly at the window boundary" do
      commit_event(project: project_a, occurred_at: occurred_at - described_class::WINDOW)

      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to eq(project_a.id)
    end

    it "ignores another user's commits" do
      other_user = create(:user)
      create(:tool_event,
        organization: organization, user: other_user, project: project_a,
        tool_name: "github", event_type: "commit", occurred_at: occurred_at)

      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to be_nil
    end

    it "ignores commit-shaped events with no project_id" do
      create(:tool_event,
        organization: organization, user: user, project: nil,
        tool_name: "github", event_type: "commit", occurred_at: occurred_at)

      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to be_nil
    end

    it "considers gitlab and bitbucket commit events too, not just github" do
      commit_event(project: project_a, occurred_at: occurred_at, tool_name: "gitlab")

      result = described_class.call(organization_id: organization.id, user_id: user.id, occurred_at: occurred_at)

      expect(result.project_id).to eq(project_a.id)
    end

    it "returns no match when user_id is blank" do
      result = described_class.call(organization_id: organization.id, user_id: nil, occurred_at: occurred_at)

      expect(result.project_id).to be_nil
      expect(result.confidence).to eq(0.0)
    end
  end
end
