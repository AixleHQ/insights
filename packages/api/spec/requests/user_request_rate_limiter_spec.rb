# frozen_string_literal: true

require "rails_helper"

# FLOW-356: one signed-in client must not be able to hold every database connection.
RSpec.describe "Per-user request rate limit", type: :request do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }

  around do |example|
    original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    example.run
  ensure
    Rails.cache = original_cache
  end

  before do
    stub_const("ENV", ENV.to_hash.merge("API_USER_RATE_LIMIT_PER_10S" => "3"))
    travel_to Time.zone.at(1_800_000_000) # start of a 10 s window
  end

  it "answers 429 with Retry-After past the limit, without touching authentication" do
    3.times do
      get "/api/v1/users/me", headers: auth_headers_for(user)
      expect(response).to have_http_status(:ok)
    end

    expect(UserSyncService).not_to receive(:sync_from_claims)
    get "/api/v1/users/me", headers: auth_headers_for(user)

    expect(response).to have_http_status(:too_many_requests)
    expect(response.headers["Retry-After"]).to eq("10")
    expect(json_response).to include(code: "rate_limit_exceeded", retry_after: 10)
  end

  it "counts each user separately" do
    4.times { get "/api/v1/users/me", headers: auth_headers_for(user) }

    get "/api/v1/users/me", headers: auth_headers_for(other_user)

    expect(response).to have_http_status(:ok)
  end

  it "opens again in the next window" do
    4.times { get "/api/v1/users/me", headers: auth_headers_for(user) }

    travel 10.seconds
    get "/api/v1/users/me", headers: auth_headers_for(user)

    expect(response).to have_http_status(:ok)
  end

  it "leaves unauthenticated requests to authentication" do
    5.times { get "/api/v1/users/me" }

    expect(response).to have_http_status(:unauthorized)
  end

  it "fails open when the cache cannot count" do
    Rails.cache = ActiveSupport::Cache::NullStore.new

    5.times { get "/api/v1/users/me", headers: auth_headers_for(user) }

    expect(response).to have_http_status(:ok)
  end

  it "does not apply to MCP telemetry ingest" do
    callbacks = Api::V1::TelemetryController._process_action_callbacks.map(&:filter)

    expect(callbacks).not_to include(:throttle_user_requests!)
    expect(Api::V1::EventsController._process_action_callbacks.map(&:filter)).to include(:throttle_user_requests!)
  end
end
