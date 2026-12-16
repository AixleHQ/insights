# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockInvocationLogs::SubproductResolver do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :bedrock, organization: organization) }
  let(:stubbed_client) { Aws::Bedrock::Client.new(region: "us-east-1", stub_responses: true) }
  let(:arn) { "arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/exampleprof1" }

  around do |example|
    original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original_cache
  end

  before do
    allow(Aws::Bedrock::Client).to receive(:new).and_return(stubbed_client)
  end

  def profile_response(name)
    {
      inference_profile_name: name,
      inference_profile_arn: arn,
      models: [],
      inference_profile_id: "profile-id",
      status: "ACTIVE",
      type: "APPLICATION"
    }
  end

  describe ".call" do
    {
      "insights" => "sonnet-4-6",
      "plan" => "opus-4-8",
      "flow" => "opus-4-7",
      "ops" => "haiku-4-5"
    }.each do |subproduct, model_suffix|
      it "resolves #{subproduct}/claude-#{model_suffix} from a #{subproduct}-prefixed profile name" do
        stubbed_client.stub_responses(:get_inference_profile, profile_response("<AWS_PROFILE>-#{subproduct}-#{model_suffix}"))

        result = described_class.call(inference_profile_arn: arn, connector: connector)
        expect(result.subproduct).to eq(subproduct)
        expect(result.model).to eq("claude-#{model_suffix}")
      end
    end

    it "returns nil for an unrecognized profile name" do
      stubbed_client.stub_responses(:get_inference_profile, profile_response("some-other-team-sonnet-4-6"))

      result = described_class.call(inference_profile_arn: arn, connector: connector)
      expect(result).to be_nil
    end

    it "returns nil for a blank inference_profile_arn without calling AWS" do
      expect(Aws::Bedrock::Client).not_to receive(:new)

      result = described_class.call(inference_profile_arn: nil, connector: connector)
      expect(result).to be_nil
    end

    it "returns nil, not raised, on AccessDeniedException (expected until the new IAM grant lands)" do
      stubbed_client.stub_responses(:get_inference_profile, "AccessDeniedException")

      result = described_class.call(inference_profile_arn: arn, connector: connector)
      expect(result).to be_nil
    end

    it "returns nil on other Bedrock service errors" do
      stubbed_client.stub_responses(:get_inference_profile, "ThrottlingException")

      result = described_class.call(inference_profile_arn: arn, connector: connector)
      expect(result).to be_nil
    end

    it "returns nil on a networking error" do
      allow(Aws::Bedrock::Client).to receive(:new).and_raise(Seahorse::Client::NetworkingError.new(StandardError.new("timeout")))

      result = described_class.call(inference_profile_arn: arn, connector: connector)
      expect(result).to be_nil
    end

    it "caches a successful resolution — a second call for the same ARN makes no AWS call" do
      stubbed_client.stub_responses(:get_inference_profile, profile_response("<AWS_PROFILE>-flow-opus-4-8"))
      described_class.call(inference_profile_arn: arn, connector: connector)

      expect(Aws::Bedrock::Client).not_to receive(:new)
      result = described_class.call(inference_profile_arn: arn, connector: connector)
      expect(result.subproduct).to eq("flow")
      expect(result.model).to eq("claude-opus-4-8")
    end

    it "does not cache an AccessDeniedException — a second call retries AWS" do
      stubbed_client.stub_responses(:get_inference_profile, "AccessDeniedException")
      described_class.call(inference_profile_arn: arn, connector: connector)

      expect(Aws::Bedrock::Client).to receive(:new).and_return(stubbed_client)
      described_class.call(inference_profile_arn: arn, connector: connector)
    end

    it "constructs the client with the connector's configured region" do
      stubbed_client.stub_responses(:get_inference_profile, profile_response("<AWS_PROFILE>-ops-haiku-4-5"))
      expect(Aws::Bedrock::Client).to receive(:new).with(region: "us-east-1").and_return(stubbed_client)

      described_class.call(inference_profile_arn: arn, connector: connector)
    end

    it "ignores a stale bare-String cache entry left over from before the Result-struct change" do
      stale_key = "bedrock_inference_profile_subproduct/#{arn}"
      Rails.cache.write(stale_key, "insights", expires_in: BedrockInvocationLogs::SubproductResolver::CACHE_TTL)
      stubbed_client.stub_responses(:get_inference_profile, profile_response("<AWS_PROFILE>-insights-sonnet-4-6"))

      result = described_class.call(inference_profile_arn: arn, connector: connector)

      expect(result).to be_a(BedrockInvocationLogs::SubproductResolver::Result)
      expect(result.subproduct).to eq("insights")
      expect(result.model).to eq("claude-sonnet-4-6")
    end

    context "system-default cross-region inference profile ARNs" do
      {
        "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.claude-opus-4-7" => "claude-opus-4-7",
        "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.claude-sonnet-4-6" => "claude-sonnet-4-6",
        "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.claude-opus-4-8" => "claude-opus-4-8",
        "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.claude-haiku-4-5-20251001-v1:0" => "claude-haiku-4-5"
      }.each do |system_arn, expected_model|
        it "resolves #{expected_model} from #{system_arn} without any AWS call" do
          expect(Aws::Bedrock::Client).not_to receive(:new)

          result = described_class.call(inference_profile_arn: system_arn, connector: connector)

          expect(result).to be_a(BedrockInvocationLogs::SubproductResolver::Result)
          expect(result.subproduct).to be_nil
          expect(result.model).to eq(expected_model)
        end
      end

      it "does not cache the result (nothing to cache — no AWS call was made)" do
        system_arn = "arn:aws:bedrock:us-east-1:123456789012:inference-profile/us.anthropic.claude-opus-4-7"

        first = described_class.call(inference_profile_arn: system_arn, connector: connector)
        second = described_class.call(inference_profile_arn: system_arn, connector: connector)

        expect(first.model).to eq("claude-opus-4-7")
        expect(second.model).to eq("claude-opus-4-7")
      end

      it "still resolves an application-inference-profile ARN via the AWS call path (no false-positive match)" do
        stubbed_client.stub_responses(:get_inference_profile, profile_response("<AWS_PROFILE>-insights-sonnet-4-6"))

        result = described_class.call(inference_profile_arn: arn, connector: connector)

        expect(result.subproduct).to eq("insights")
        expect(result.model).to eq("claude-sonnet-4-6")
      end
    end
  end
end
