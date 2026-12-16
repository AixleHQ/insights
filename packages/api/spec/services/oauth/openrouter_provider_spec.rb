# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Oauth::OpenrouterProvider, type: :service do
  let(:connector) { instance_double('OrganizationConnector', access_token: 'sk-or-test123') }
  let(:provider) { described_class.new(connector) }

  describe '#test_connection' do
    context 'when the API key is valid' do
      it 'returns success' do
        stub_request(:get, 'https://openrouter.ai/api/v1/models')
          .with(headers: { 'Authorization' => 'Bearer sk-or-test123' })
          .to_return(status: 200, body: '{"data":[]}', headers: { 'Content-Type' => 'application/json' })

        result = provider.test_connection

        expect(result[:success]).to be true
      end
    end

    context 'when the API key is invalid (401)' do
      it 'returns failure with error message' do
        stub_request(:get, 'https://openrouter.ai/api/v1/models')
          .to_return(status: 401, body: '{"error":"unauthorized"}')

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to eq('Invalid API key')
      end
    end

    context 'when the API key is forbidden (403)' do
      it 'returns failure with error message' do
        stub_request(:get, 'https://openrouter.ai/api/v1/models')
          .to_return(status: 403, body: '{"error":"forbidden"}')

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to eq('Invalid API key')
      end
    end

    context 'when the API returns another error status' do
      it 'returns failure with status code in message' do
        stub_request(:get, 'https://openrouter.ai/api/v1/models')
          .to_return(status: 500, body: '{}')

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('500')
      end
    end

    context 'when a network error occurs' do
      it 'returns failure with connection error message' do
        stub_request(:get, 'https://openrouter.ai/api/v1/models')
          .to_raise(Faraday::ConnectionFailed.new('connection refused'))

        result = provider.test_connection

        expect(result[:success]).to be false
        expect(result[:error]).to include('Connection error')
      end
    end
  end

  describe '#api_key_owner_map (AIX-830)' do
    let(:keys_url) { 'https://openrouter.ai/api/v1/keys' }

    it 'maps a key hash to the email embedded in its name' do
      stub_request(:get, keys_url).with(query: hash_including({ 'offset' => '0' }))
        .to_return(
          status: 200,
          body: { data: [ { 'hash' => 'h_alice', 'name' => 'Dev Key [alice@corp.com]', 'creator_user_id' => 'user_1' } ] }.to_json,
          headers: { 'Content-Type' => 'application/json' }
        )

      expect(provider.api_key_owner_map).to eq(
        'h_alice' => { email: 'alice@corp.com', openrouter_key_name: 'Dev Key [alice@corp.com]' }
      )
    end

    it 'falls back to creator_user_id as external_user_id when the name has no email' do
      stub_request(:get, keys_url).with(query: hash_including({ 'offset' => '0' }))
        .to_return(
          status: 200,
          body: { data: [ { 'hash' => 'h_svc', 'name' => 'CI service key', 'creator_user_id' => 'user_9' } ] }.to_json,
          headers: { 'Content-Type' => 'application/json' }
        )

      expect(provider.api_key_owner_map).to eq(
        'h_svc' => { external_user_id: 'user_9', openrouter_key_name: 'CI service key' }
      )
    end

    it 'returns {} when the keys endpoint is forbidden (no management key)' do
      stub_request(:get, keys_url).with(query: hash_including({ 'offset' => '0' }))
        .to_return(status: 403, body: '{"error":"forbidden"}')

      expect(provider.api_key_owner_map).to eq({})
    end
  end

  describe '#fetch_activity per-key attribution (AIX-830)' do
    let(:keys_url) { 'https://openrouter.ai/api/v1/keys' }
    let(:date) { Date.parse('2026-04-29') }

    before do
      stub_request(:get, keys_url).with(query: hash_including({ 'offset' => '0' }))
        .to_return(
          status: 200,
          body: { data: [ { 'hash' => 'h_alice', 'name' => 'Dev Key [alice@corp.com]', 'creator_user_id' => 'user_1' } ] }.to_json,
          headers: { 'Content-Type' => 'application/json' }
        )
      stub_request(:get, 'https://openrouter.ai/api/v1/activity')
        .with(query: { 'date' => date.iso8601, 'api_key_hash' => 'h_alice' })
        .to_return(
          status: 200,
          body: {
            data: [ {
              'model' => 'openai/gpt-4.1', 'endpoint_id' => 'ep-1', 'provider_name' => 'OpenAI',
              'usage' => 0.015, 'prompt_tokens' => 50, 'completion_tokens' => 125, 'requests' => 5
            } ]
          }.to_json,
          headers: { 'Content-Type' => 'application/json' }
        )
    end

    it 'fetches per key and stamps the resolved owner email onto each row' do
      rows = provider.fetch_activity(start_date: date, end_date: date)

      expect(rows.size).to eq(1)
      row = rows.first
      expect(row[:metadata][:email]).to eq('alice@corp.com')
      expect(row[:metadata][:openrouter_api_key_hash]).to eq('h_alice')
      expect(row[:metadata][:aggregation_level]).to eq('daily_key_endpoint_model')
      # The key hash scopes the external_id so per-key rows stay distinct; endpoint_id is never a user id.
      expect(row[:external_id]).to include('h_alice')
    end

    it 'falls back to the unfiltered aggregate (pooled) when the keys API is unavailable' do
      stub_request(:get, keys_url).with(query: hash_including({ 'offset' => '0' }))
        .to_return(status: 403, body: '{}')
      stub_request(:get, 'https://openrouter.ai/api/v1/activity')
        .with(query: { 'date' => date.iso8601 })
        .to_return(
          status: 200,
          body: { data: [ { 'model' => 'openai/gpt-4.1', 'endpoint_id' => 'ep-1', 'provider_name' => 'OpenAI', 'usage' => 0.01, 'prompt_tokens' => 10, 'completion_tokens' => 20 } ] }.to_json,
          headers: { 'Content-Type' => 'application/json' }
        )

      rows = provider.fetch_activity(start_date: date, end_date: date)

      expect(rows.size).to eq(1)
      expect(rows.first[:metadata][:aggregation_level]).to eq('daily_endpoint_model')
      expect(rows.first[:metadata]).not_to have_key(:openrouter_api_key_hash)
      expect(rows.first[:metadata]).not_to have_key(:email)
    end
  end
end
