# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvent, "canonical column readers" do
  let(:organization) { create(:organization) }

  def event(**attrs)
    create(:tool_event, organization: organization, **attrs)
  end

  describe "otlp channel scopes" do
    let!(:otlp)     { event(ingest_channel: "otlp") }
    let!(:package)  { event(ingest_channel: "package", metadata: { "ingest_channel" => "otlp" }) }
    let!(:other)    { event(ingest_channel: "other") }

    it "ingested_via_otlp reads the column" do
      expect(described_class.ingested_via_otlp).to contain_exactly(otlp)
    end

    it "not_ingested_via_otlp is the exact complement" do
      expect(described_class.not_ingested_via_otlp).to contain_exactly(package, other)
    end
  end

  describe ".with_prompt_id" do
    let!(:match)   { event(prompt_id: "p-1") }
    let!(:other)   { event(prompt_id: "p-2") }
    let!(:in_meta) { event(metadata: { "prompt_id" => "p-1" }) }

    it "matches the column only" do
      expect(described_class.with_prompt_id("p-1")).to contain_exactly(match)
    end

    it "uses the (organization_id, prompt_id) index shape" do
      sql = described_class.where(organization_id: organization.id).with_prompt_id("p-1").to_sql

      expect(sql).to include("\"prompt_id\" = 'p-1'")
      expect(sql).not_to include("metadata")
    end
  end
end
