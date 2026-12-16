# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Rails parameter filtering" do
  let(:filter) { ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters) }

  it "filters keycloak_sub from request logs" do
    filtered = filter.filter("keycloak_sub" => "abc-123-real-sub", "other" => "visible")

    expect(filtered["keycloak_sub"]).to eq("[FILTERED]")
    expect(filtered["other"]).to eq("visible")
  end

  it "filters client_secret and api_token" do
    filtered = filter.filter("client_secret" => "super-secret", "api_token" => "tok_xyz", "safe" => "visible")

    expect(filtered["client_secret"]).to eq("[FILTERED]")
    expect(filtered["api_token"]).to eq("[FILTERED]")
    expect(filtered["safe"]).to eq("visible")
  end

  # FLOW-fix: prompts, replies and raw payloads never reach the Rails log or Rollbar.
  it "hides content keys and whole OTLP bodies, keeping ids and sizes" do
    filtered = filter.filter(
      "resourceLogs" => [ { "scopeLogs" => [ { "logRecords" => [ { "prompt" => "CANARY-otlp" } ] } ] } ],
      "event_text" => { "user_text" => "CANARY-user", "assistant_text" => "CANARY-assistant", "tool_event_id" => "te-1" },
      "tool_event" => { "metadata" => { "prompt_text" => "CANARY-prompt", "prompt_id" => "p-1", "prompt_length" => 11 } },
      "raw_payload" => "CANARY-raw", "sanitized_payload" => "CANARY-sanitized"
    )

    expect(filtered.to_s).not_to include("CANARY")
    expect(filtered["resourceLogs"]).to eq("[FILTERED]")
    expect(filtered.dig("event_text", "tool_event_id")).to eq("te-1")
    expect(filtered.dig("tool_event", "metadata")).to include("prompt_id" => "p-1", "prompt_length" => 11)
  end

  it "names the same keys in Rollbar's scrub_fields" do
    expect(Rollbar.configuration.scrub_fields).to include(*CONTENT_PARAMETER_KEYS.map(&:to_sym))
  end
end
