# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::CanonicalModelResolver do
  describe ".resolve" do
    it "strips an Anthropic date suffix" do
      expect(described_class.resolve("claude-3-5-sonnet-20241022")).to eq("claude-3-5-sonnet")
    end

    it "strips a Bedrock vendor prefix and version suffix" do
      expect(described_class.resolve("anthropic.claude-sonnet-4-6-20250514-v1:0")).to eq("claude-sonnet-4-6")
    end

    it "strips a Bedrock region + vendor prefix" do
      expect(described_class.resolve("us.anthropic.claude-opus-4-6-v2:0")).to eq("claude-opus-4-6")
    end

    it "lowercases and keeps an already-canonical key" do
      expect(described_class.resolve("Claude-Sonnet-4-6")).to eq("claude-sonnet-4-6")
    end

    it "returns nil for blank input" do
      expect(described_class.resolve(nil)).to be_nil
      expect(described_class.resolve("")).to be_nil
    end

    it "falls back to the normalized raw string when no rule matches" do
      expect(described_class.resolve("gpt-4o")).to eq("gpt-4o")
    end
  end
end
