# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::VendorCategory do
  describe ".for" do
    it "maps seat rows to Seat regardless of provider" do
      expect(described_class.for(provider: "cursor", billing_model: "seat")).to eq("Seat")
      expect(described_class.for(provider: "github_copilot", billing_model: "seat")).to eq("Seat")
    end

    it "maps cloud_cost rows to Cloud" do
      expect(described_class.for(provider: "bedrock", billing_model: "cloud_cost")).to eq("Cloud")
    end

    it "maps token-API usage to API" do
      %w[anthropic openai openrouter gemini].each do |provider|
        expect(described_class.for(provider: provider, billing_model: "usage")).to eq("API")
      end
    end

    it "maps Cursor/Copilot usage to IDE" do
      expect(described_class.for(provider: "cursor", billing_model: "usage")).to eq("IDE")
      expect(described_class.for(provider: "github_copilot", billing_model: "usage")).to eq("IDE")
    end

    it "falls back to Other for an unknown usage provider" do
      expect(described_class.for(provider: "mystery", billing_model: "usage")).to eq("Other")
    end
  end
end
