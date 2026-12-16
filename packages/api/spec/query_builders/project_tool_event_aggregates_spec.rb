# frozen_string_literal: true

require "rails_helper"

RSpec.describe ProjectToolEventAggregates do
  describe ".for_project_ids" do
    let(:user) { create(:user) }
    let(:org_a) { create(:organization) }
    let(:org_b) { create(:organization) }
    let(:project_a) { create(:project, organization: org_a, owner: nil) }
    let(:project_b) { create(:project, organization: org_b, owner: nil) }
    let(:personal) { create(:project, owner: user, organization: nil) }

    before do
      create(:tool_event, organization: org_a, project: project_a, user: user, cost_usd: 1.0)
      create(:tool_event, organization: org_b, project: project_b, user: user, cost_usd: 2.0)
      create(:tool_event, organization: create(:organization), project: personal, user: user, cost_usd: 4.0)
    end

    it "accepts an array of organization ids" do
      stats = described_class.for_project_ids([ project_a.id, project_b.id ], organization_id: [ org_a.id, org_b.id ])

      expect(stats[project_a.id].event_count).to eq(1)
      expect(stats[project_b.id].total_cost_usd).to eq(2.0)
    end

    it "excludes events from organizations outside the array" do
      stats = described_class.for_project_ids([ project_a.id, project_b.id ], organization_id: [ org_a.id ])

      expect(stats.keys).to eq([ project_a.id ])
    end

    it "ORs an array of organization ids with user_id" do
      stats = described_class.for_project_ids(
        [ project_a.id, project_b.id, personal.id ], organization_id: [ org_a.id, org_b.id ], user_id: user.id
      )

      expect(stats.keys).to contain_exactly(project_a.id, project_b.id, personal.id)
    end

    it "raises when neither an organization id nor a user id is supplied" do
      expect { described_class.for_project_ids([ project_a.id ], organization_id: []) }
        .to raise_error(ArgumentError, /must supply/)
    end
  end
end
