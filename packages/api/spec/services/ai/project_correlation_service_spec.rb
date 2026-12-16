# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ai::ProjectCorrelationService do
  let(:organization) { create(:organization) }

  def resolve(name)
    described_class.resolve(organization: organization, project_name: name)
  end

  describe ".resolve" do
    it "matches an organization project by exact name, case-insensitively and trimmed" do
      project = create(:project, organization: organization, name: "Aixle Flow")

      result = resolve("  aixle FLOW ")

      expect(result.project).to eq(project)
      expect(result.reason).to be_nil
    end

    it "does not match on a partial name" do
      create(:project, organization: organization, name: "Aixle Flow Backend")

      expect(resolve("Aixle Flow")).to have_attributes(project: nil, reason: :no_match)
    end

    it "stays unattributed when two projects in the organization share the name" do
      create(:project, organization: organization, name: "Aixle Flow")
      create(:project, organization: organization, name: "aixle flow")

      expect(resolve("Aixle Flow")).to have_attributes(project: nil, reason: :ambiguous)
    end

    it "never matches a project of another organization" do
      create(:project, organization: create(:organization), name: "Aixle Flow")

      expect(resolve("Aixle Flow")).to have_attributes(project: nil, reason: :no_match)
    end

    it "ignores inactive projects" do
      create(:project, :inactive, organization: organization, name: "Aixle Flow")

      expect(resolve("Aixle Flow")).to have_attributes(project: nil, reason: :no_match)
    end

    it "ignores personal projects" do
      create(:project, :personal, name: "Aixle Flow")

      expect(resolve("Aixle Flow")).to have_attributes(project: nil, reason: :no_match)
    end

    it "matches the single active project when an inactive one shares its name" do
      create(:project, :inactive, organization: organization, name: "Aixle Flow")
      active = create(:project, organization: organization, name: "Aixle Flow")

      expect(resolve("Aixle Flow").project).to eq(active)
    end

    it "reports a blank name without querying" do
      expect(resolve(" ")).to have_attributes(project: nil, reason: :blank)
      expect(resolve(nil)).to have_attributes(project: nil, reason: :blank)
    end
  end
end
