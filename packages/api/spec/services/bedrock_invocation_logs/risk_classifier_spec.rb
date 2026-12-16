# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::RiskClassifier do
  describe ".call" do
    it "returns risk_level none when given no text" do
      result = described_class.call(nil, nil)

      expect(result).to eq(risk_level: "none", risk_score: 0, categories: [])
    end

    it "returns risk_level none when the text has no sensitive-looking content" do
      result = described_class.call("please fix the bug", "done, fixed it")

      expect(result[:risk_level]).to eq("none")
      expect(result[:risk_score]).to eq(0)
    end

    it "flags a secret pattern as high risk (secrets weight 3 clears the high threshold)" do
      secret = "sk-ant-#{'a' * 24}"

      result = described_class.call("here is my key #{secret}", nil)

      expect(result[:risk_level]).to eq("high")
      expect(result[:risk_score]).to eq(3)
      expect(result[:categories]).to eq([ "secrets" ])
    end

    it "flags a PII pattern (email) as medium risk (pii weight 1 clears the medium threshold)" do
      result = described_class.call("contact me at dev@example.com", nil)

      expect(result[:risk_level]).to eq("medium")
      expect(result[:risk_score]).to eq(1)
      expect(result[:categories]).to eq([ "pii" ])
    end

    it "scans both request_text and response_text together" do
      secret = "AKIA#{'A' * 16}"

      result = described_class.call("nothing here", "leaked: #{secret}")

      expect(result[:risk_level]).to eq("high")
      expect(result[:categories]).to eq([ "secrets" ])
    end

    it "escalates to critical once accumulated score reaches the critical threshold" do
      result = described_class.call("aws key AKIA#{'A' * 16} and github token ghp_#{'a' * 24}", nil)

      expect(result[:risk_score]).to eq(6)
      expect(result[:risk_level]).to eq("critical")
    end

    it "reads patterns from the active SanitizationPolicy when present" do
      policy = create(:sanitization_policy,
        classification_rules: { "patterns" => [ { "name" => "custom_secret", "regex" => "CUSTOM-[0-9]{6}" } ] })
      allow(SanitizationPolicy).to receive(:current).and_return(policy)

      result = described_class.call("token is CUSTOM-123456", nil)

      expect(result[:risk_level]).not_to eq("none")
      expect(result[:categories]).to eq([ "pii" ])
    end

    it "falls back to DEFAULT_PATTERNS when no policy is active" do
      allow(SanitizationPolicy).to receive(:current).and_return(nil)

      result = described_class.call("my key is sk-ant-#{'a' * 24}", nil)

      expect(result[:risk_level]).to eq("high")
    end
  end
end
