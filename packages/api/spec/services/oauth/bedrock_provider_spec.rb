# frozen_string_literal: true

require "rails_helper"

RSpec.describe Oauth::BedrockProvider do
  let(:organization) { create(:organization) }
  let(:connector) { create(:organization_connector, :bedrock, organization: organization) }
  let(:provider) { described_class.new(connector) }
  let(:stubbed_client) { Aws::Bedrock::Client.new(region: "us-east-1", stub_responses: true) }

  before do
    allow(Aws::Bedrock::Client).to receive(:new).and_return(stubbed_client)
  end

  describe "#test_connection" do
    it "returns success when the logging-configuration call succeeds" do
      result = provider.test_connection
      expect(result).to eq({ success: true })
    end

    it "returns failure with a task-role-permissions hint on AccessDeniedException" do
      stubbed_client.stub_responses(:get_model_invocation_logging_configuration, "AccessDeniedException")

      result = provider.test_connection
      expect(result[:success]).to be false
      expect(result[:error]).to include("ECS task role is missing Bedrock observability permissions")
    end

    it "returns failure on other Bedrock service errors" do
      stubbed_client.stub_responses(:get_model_invocation_logging_configuration, "ThrottlingException")

      result = provider.test_connection
      expect(result[:success]).to be false
      expect(result[:error]).to include("Bedrock API error")
    end

    it "constructs the client with the connector's configured region" do
      expect(Aws::Bedrock::Client).to receive(:new).with(region: "us-east-1").and_return(stubbed_client)
      provider.test_connection
    end

    it "returns a config error when the region is missing" do
      allow(Aws::Bedrock::Client).to receive(:new).and_raise(Aws::Errors::MissingRegionError)

      result = provider.test_connection
      expect(result).to eq({ success: false, error: "Region is required in connector config" })
    end

    it "returns failure when no AWS credentials are available (e.g. task role not attached)" do
      allow(Aws::Bedrock::Client).to receive(:new).and_raise(Aws::Errors::MissingCredentialsError)

      result = provider.test_connection
      expect(result[:success]).to be false
      expect(result[:error]).to include("ECS task role is not attached or not assumable")
    end

    it "returns failure on a networking error reaching AWS" do
      allow(Aws::Bedrock::Client).to receive(:new).and_raise(Seahorse::Client::NetworkingError.new(StandardError.new("connection timed out")))

      result = provider.test_connection
      expect(result[:success]).to be false
      expect(result[:error]).to include("Network error reaching AWS")
    end
  end
end
