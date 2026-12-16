# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::OpenaiProjectResolver do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }

  describe ".call" do
    it "resolves an OpenAI project id to a Project via ProjectSetting" do
      ProjectSetting.set(project, described_class::SETTING_KEY, "proj_X")

      result = described_class.call(organization: organization, openai_project_id: "proj_X")

      expect(result).to eq(project.id)
    end

    it "returns nil when no project claims the OpenAI id" do
      expect(described_class.call(organization: organization, openai_project_id: "proj_unknown")).to be_nil
    end

    it "does not cross organization boundaries" do
      other_org = create(:organization)
      other_project = create(:project, organization: other_org)
      ProjectSetting.set(other_project, described_class::SETTING_KEY, "proj_X")

      expect(described_class.call(organization: organization, openai_project_id: "proj_X")).to be_nil
    end

    it "returns nil for blank inputs" do
      expect(described_class.call(organization: organization, openai_project_id: nil)).to be_nil
      expect(described_class.call(organization: nil, openai_project_id: "proj_X")).to be_nil
    end
  end
end
