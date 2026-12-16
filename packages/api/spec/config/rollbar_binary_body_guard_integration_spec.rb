# frozen_string_literal: true

require "rails_helper"
require "stringio"

# Proves the contract RollbarBinaryBodyGuard exists for: a gzip request body (the
# Otel / Ingest shape) must not crash Rollbar's item build. Drives Rollbar's own
# extractor + Item#build with the live config (config.enabled is false in tests, so
# use the private build_item path like the AIX-716 evidence spec).
RSpec.describe "Rollbar binary request body handling" do
  let(:path) { "/api/v1/otel/logs" }
  let(:gzip_body) { ActiveSupport::Gzip.compress('{"resourceLogs":[]}') }
  let(:extractor) { Object.new.extend(Rollbar::RequestDataExtractor) }

  def rack_env_for(input)
    env = Rack::MockRequest.env_for(
      "https://staging.example.test#{path}",
      method: "POST",
      input: input,
      "CONTENT_TYPE" => "application/json"
    )
    env["HTTP_CONTENT_ENCODING"] = "gzip"
    # Rails sets this on every real request; Rollbar's extractor reads it.
    env["action_dispatch.parameter_filter"] = Rails.application.config.filter_parameters
    env
  end

  # Builds the real Rollbar payload via the private 6-arg build_item (Rollbar.error
  # short-circuits when disabled), as the AIX-716 spec pins.
  def build_rollbar_payload(env)
    item = nil
    Rollbar.scoped(request: proc { extractor.extract_request_data_from_rack(env) }) do
      item = Rollbar.notifier.send(:build_item, "error", "binary-body probe", nil, {}, nil, false)
    end
    item.payload
  end

  it "reproduces the crash without the guard (regression anchor)" do
    env = rack_env_for(gzip_body)

    expect { build_rollbar_payload(env) }.to raise_error(JSON::GeneratorError, /\\x8B|ASCII-8BIT/)
  end

  it "builds a serializable payload after the guard neutralizes the body" do
    env = rack_env_for(gzip_body)

    RollbarBinaryBodyGuard.new(->(_e) { [ 200, {}, [] ] }).call(env)
    payload = build_rollbar_payload(env)

    expect { JSON.generate(payload) }.not_to raise_error
    expect(payload.dig("data", :request, :body)).to include(RollbarBinaryBodyGuard::PLACEHOLDER)
  end

  it "leaves a normal JSON request body intact through the same pipeline" do
    env = rack_env_for('{"resourceLogs":[]}')
    env.delete("HTTP_CONTENT_ENCODING")

    RollbarBinaryBodyGuard.new(->(_e) { [ 200, {}, [] ] }).call(env)
    payload = build_rollbar_payload(env)

    expect { JSON.generate(payload) }.not_to raise_error
    expect(payload.dig("data", :request, :body)).not_to include(RollbarBinaryBodyGuard::PLACEHOLDER)
  end
end
