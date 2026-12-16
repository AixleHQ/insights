# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::TextSanitizer do
  describe ".call" do
    context "when no SanitizationPolicy is active (fallback to DEFAULT_PATTERNS)" do
      it "redacts an Anthropic-shaped secret" do
        secret = "sk-ant-#{'a' * 24}"
        result = described_class.call("here is my key #{secret}")

        expect(result).to include("[REDACTED]")
        expect(result).not_to include(secret)
      end

      it "redacts an AWS access key" do
        result = described_class.call("AKIA#{'A' * 16}")

        expect(result).to eq("[REDACTED]")
      end

      it "masks an email address rather than redacting it" do
        result = described_class.call("contact me at dev@example.com please")

        expect(result).not_to include("dev@example.com")
        expect(result).to include("*")
      end

      it "leaves non-matching text unchanged" do
        text = "just some ordinary prompt text with no secrets"
        expect(described_class.call(text)).to eq(text)
      end

      it "returns blank input unchanged without raising" do
        expect(described_class.call(nil)).to be_nil
        expect(described_class.call("")).to eq("")
      end
    end

    context "when a SanitizationPolicy row is active" do
      before do
        create(:sanitization_policy, :active,
               classification_rules: { patterns: [ { name: "api_key", regex: 'sekrit-[A-Za-z0-9]{10,}' } ] },
               sanitization_rules: { actions: [ { pattern: "api_key", action: "redact", replacement: "[GONE]" } ] })
      end

      it "sanitizes using the DB policy's classification_rules/sanitization_rules shape" do
        result = described_class.call("token: sekrit-abcdefghij1234")

        expect(result).to eq("token: [GONE]")
      end

      it "does not touch text that the DB policy's patterns don't match" do
        text = "no secrets in this string at all"
        expect(described_class.call(text)).to eq(text)
      end

      it "supports the mask action with a custom mask_char and visible_chars" do
        create(:sanitization_policy, :active,
               classification_rules: { patterns: [ { name: "phone", regex: '\d{3}-\d{3}-\d{4}' } ] },
               sanitization_rules: { actions: [ { pattern: "phone", action: "mask", mask_char: "#", visible_chars: 2 } ] })

        result = described_class.call("call 555-123-4567 now")

        expect(result).to match(/55#+67/)
        expect(result).not_to include("555-123-4567")
      end
    end

    context "when a stored pattern's regex is invalid" do
      before do
        create(:sanitization_policy, :active,
               classification_rules: { patterns: [ { name: "broken", regex: "(unclosed" } ] },
               sanitization_rules: { actions: [ { pattern: "broken", action: "redact" } ] })
      end

      it "skips the broken pattern and returns the original text instead of raising" do
        expect { described_class.call("some text") }.not_to raise_error
        expect(described_class.call("some text")).to eq("some text")
      end
    end
  end
end
