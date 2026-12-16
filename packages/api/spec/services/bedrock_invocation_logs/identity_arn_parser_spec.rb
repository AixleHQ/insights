# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::IdentityArnParser do
  describe ".call" do
    it "extracts the email from an SSO assumed-role ARN's session name" do
      arn = "arn:aws:sts::123456789012:assumed-role/AWSReservedSSO_Example-AI-<AWS_PROFILE>_x/dev@example.com"

      expect(described_class.call(arn)).to eq("dev@example.com")
    end

    it "returns nil for an IAM user ARN (no assumed-role segment)" do
      arn = "arn:aws:iam::123456789012:user/dev"

      expect(described_class.call(arn)).to be_nil
    end

    it "returns nil for a root account ARN" do
      arn = "arn:aws:iam::123456789012:root"

      expect(described_class.call(arn)).to be_nil
    end

    it "returns nil for a malformed/garbage string" do
      expect(described_class.call("not-an-arn")).to be_nil
    end

    it "returns nil when the assumed-role session name is not email-shaped" do
      arn = "arn:aws:sts::123456789012:assumed-role/ecsInstanceRole/i-0123456789abcdef0"

      expect(described_class.call(arn)).to be_nil
    end

    it "returns nil for blank input" do
      expect(described_class.call(nil)).to be_nil
      expect(described_class.call("")).to be_nil
    end

    it "logs at debug (not warn) when it can't derive an email" do
      expect(Rails.logger).to receive(:debug).with(/not an assumed-role ARN/)

      described_class.call("arn:aws:iam::123456789012:user/dev")
    end
  end
end
