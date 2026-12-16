# frozen_string_literal: true

require "rails_helper"

RSpec.describe Connectors::IngestTokenReveal do
  subject(:result) { described_class.call(connector) }

  describe "a token-bearing connector with a readable token" do
    let(:connector) { create(:organization_connector, :otel) }

    it "succeeds and returns the plaintext token" do
      expect(result).to be_success
      expect(result.token).to eq(connector.plaintext_token)
      expect(result.error).to be_nil
    end
  end

  describe "a connector that does not use an ingest token" do
    let(:connector) { create(:organization_connector, :github) }

    it "fails with :not_token_bearing and no token" do
      expect(result).not_to be_success
      expect(result.error).to eq(:not_token_bearing)
      expect(result.token).to be_nil
    end
  end

  describe "a token-bearing connector whose token cannot be read back" do
    let(:connector) { create(:organization_connector, :otel) }

    before { connector.update_columns(access_token: nil) }

    it "fails with :token_not_retrievable" do
      expect(result).not_to be_success
      expect(result.error).to eq(:token_not_retrievable)
      expect(result.token).to be_nil
    end
  end

  describe "a nil connector" do
    let(:connector) { nil }

    it "fails with :not_token_bearing rather than raising" do
      expect(result).not_to be_success
      expect(result.error).to eq(:not_token_bearing)
    end
  end
end
