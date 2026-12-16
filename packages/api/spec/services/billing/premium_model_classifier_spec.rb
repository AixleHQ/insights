# frozen_string_literal: true

require "rails_helper"

RSpec.describe Billing::PremiumModelClassifier do
  describe ".premium?" do
    it "classifies Anthropic opus (incl. Bedrock-prefixed + date-suffixed) as premium" do
      expect(described_class.premium?("claude-opus-4")).to be(true)
      expect(described_class.premium?("anthropic.claude-opus-4-20250514-v1:0")).to be(true)
      expect(described_class.premium?("us.anthropic.claude-opus-4-1")).to be(true)
    end

    it "classifies max / thinking variants as premium" do
      expect(described_class.premium?("claude-sonnet-4-max")).to be(true)
      expect(described_class.premium?("claude-3-7-sonnet-thinking")).to be(true)
      expect(described_class.premium?("gpt-5-max-thinking")).to be(true)
    end

    it "classifies the OpenAI o1/o3 reasoning series as premium" do
      expect(described_class.premium?("o1")).to be(true)
      expect(described_class.premium?("o3-mini")).to be(true)
    end

    it "classifies sonnet / haiku / mini / flash / gpt-4o as standard" do
      expect(described_class.premium?("claude-sonnet-4")).to be(false)
      expect(described_class.premium?("claude-haiku-4-5")).to be(false)
      expect(described_class.premium?("gpt-4o")).to be(false)
      expect(described_class.premium?("gpt-4o-mini")).to be(false)
      expect(described_class.premium?("gemini-2-flash")).to be(false)
    end

    it "defaults unknown / blank models to standard (conservative)" do
      expect(described_class.premium?("some-new-model")).to be(false)
      expect(described_class.premium?(nil)).to be(false)
      expect(described_class.premium?("")).to be(false)
    end
  end
end
