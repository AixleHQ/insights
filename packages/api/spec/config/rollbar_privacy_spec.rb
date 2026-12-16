# frozen_string_literal: true

require "rails_helper"
require "rack/mock"
require "rollbar/plugins/rails/controller_methods"
require "rollbar/request_data_extractor"

RSpec.describe "Rollbar runtime privacy configuration" do
  let(:person_canary) { "CANARY714-PERSON-uuid" }
  let(:full_ip) { "203.0.113.42" }
  let(:extractor) { Object.new.extend(Rollbar::RequestDataExtractor) }
  let(:controller) do
    Class.new do
      include Rollbar::Rails::ControllerMethods

      attr_reader :current_user

      def initialize(current_user)
        @current_user = current_user
      end
    end.new(Struct.new(:id).new(person_canary))
  end
  let(:sensitive_params) do
    {
      email: "CANARY714-EMAIL@example.com",
      webhook_token: "CANARY714-webhook-token",
      user_id: "CANARY714-user-id",
      sub: "CANARY714-sub",
      jti: "CANARY714-jti",
      sid: "CANARY714-sid",
      # FLOW-fix: conversation content.
      resourceLogs: "CANARY714-otlp-body",
      prompt_text: "CANARY714-prompt-text",
      assistant_text: "CANARY714-assistant-text",
      user_text: "CANARY714-user-text",
      raw_payload: "CANARY714-raw-payload",
      sanitized_payload: "CANARY714-sanitized-payload"
    }
  end
  let(:safe_params) do
    {
      subproduct: "analytics",
      tool_name: "claude_code",
      project_name: "privacy-hardening"
    }
  end
  let(:raw_request_body) { sensitive_params.merge(safe_params).to_json }
  let(:header_canaries) do
    {
      "HTTP_FORWARDED" => [ "Forwarded", "for=203.0.113.43" ],
      "HTTP_CLIENT_IP" => [ "Client-Ip", "203.0.113.44" ],
      "HTTP_TRUE_CLIENT_IP" => [ "True-Client-Ip", "203.0.113.45" ],
      "HTTP_X_CLIENT_IP" => [ "X-Client-Ip", "203.0.113.46" ],
      "HTTP_X_CLUSTER_CLIENT_IP" => [ "X-Cluster-Client-Ip", "203.0.113.47" ],
      "HTTP_FASTLY_CLIENT_IP" => [ "Fastly-Client-Ip", "203.0.113.48" ],
      "HTTP_FLY_CLIENT_IP" => [ "Fly-Client-Ip", "203.0.113.49" ],
      "HTTP_X_FORWARDED_FOR" => [ "X-Forwarded-For", full_ip ],
      "HTTP_X_REAL_IP" => [ "X-Real-Ip", "203.0.113.51" ],
      "HTTP_CF_CONNECTING_IP" => [ "Cf-Connecting-Ip", "203.0.113.52" ],
      "HTTP_X_WEBHOOK_SECRET" => [ "X-Webhook-Secret", "CANARY714-webhook-secret" ]
    }
  end
  let(:rack_env) do
    Rack::MockRequest.env_for(
      "https://example.test/api/v1/test",
      method: "POST",
      input: raw_request_body,
      "CONTENT_TYPE" => "application/json",
      "REMOTE_ADDR" => full_ip,
      **header_canaries.transform_values(&:last)
    ).tap do |env|
      env["action_controller.instance"] = controller
      env["action_dispatch.parameter_filter"] = []
    end
  end
  let(:payload) do
    item = nil
    Rollbar.scoped(
      request: proc { extractor.extract_request_data_from_rack(rack_env) },
      person: proc { extractor.extract_person_data_from_controller(rack_env) }
    ) do
      item = Rollbar.notifier.send(:build_item, "error", "AIX-714 runtime probe", nil, {}, nil, false)
    end
    item.payload
  end
  let(:data) { payload.fetch("data") }
  let(:serialized_payload) { payload.to_json }

  it "does not attach current_user identity to a request-scoped report" do
    expect(data.keys).not_to include(:person, "person")
    expect(serialized_payload).not_to include(person_canary)

    expect(controller.current_user.id).to eq(person_canary)
  end

  it "anonymizes the request client IP before payload serialization" do
    expect(data.dig(:request, :user_ip)).to eq("203.0.113.0")
    expect(serialized_payload).not_to include(full_ip)

    expect(rack_env["REMOTE_ADDR"]).to eq(full_ip)
  end

  context "with an IPv6 client address" do
    let(:full_ip) { "2001:db8:abcd:1234:5678:90ab:cdef:7140" }
    let(:header_canaries) { super().except("HTTP_X_REAL_IP", "HTTP_X_FORWARDED_FOR") }

    it "anonymizes the address to its /48 prefix before payload serialization" do
      expect(data.dig(:request, :user_ip)).to eq("2001:db8:abcd::")
      expect(serialized_payload).not_to include(full_ip)

      expect(rack_env["REMOTE_ADDR"]).to eq(full_ip)
    end
  end

  it "scrubs named fields and client headers while retaining safe names" do
    sensitive_params.each_value { |canary| expect(serialized_payload).not_to include(canary) }
    header_canaries.each_value do |normalized_header, canary|
      expect(data.dig(:request, :headers, normalized_header)).to eq("******")
      expect(serialized_payload).not_to include(canary)
    end

    expect(serialized_payload).to include(safe_params.fetch(:subproduct))
    expect(serialized_payload).to include(safe_params.fetch(:tool_name))
    expect(serialized_payload).to include(safe_params.fetch(:project_name))

    expect(raw_request_body).to include(*sensitive_params.values)
    header_canaries.each { |header, (_normalized, value)| expect(rack_env[header]).to eq(value) }
    raw_values = sensitive_params.values + header_canaries.values.map(&:last)
    observed_body = JSON.parse(data.dig(:request, :body))
    observed_headers = data.dig(:request, :headers)
  end

  it "uses Rollbar-normalized header names and exact subproduct exemption" do
    request_body = JSON.parse(data.dig(:request, :body))

    expect(Rollbar.configuration.scrub_headers).to include(*header_canaries.values.map(&:first))
    expect(Rollbar.configuration.scrub_whitelist).to include(:subproduct)
    expect(Rollbar.configuration.scrub_whitelist).not_to include(:sub)
    expect(request_body.fetch("sub")).to eq("******")
    expect(request_body.fetch("subproduct")).to eq("analytics")
  end

  # AC1 is enforced in two independent places: config.person_method = nil stops the
  # data being collected, and RollbarPrivacySanitizer removes the person node from
  # the payload. The payload-level examples above pass on the sanitizer alone, so
  # reverting person_method would not fail any of them. This one isolates the
  # collection step: it calls the extractor directly, before any transform runs.
  it "collects no person data at the extractor, independently of the sanitizer" do
    person_data = extractor.extract_person_data_from_controller(rack_env)

    expect(person_data).to eq({})
    expect(Rollbar.configuration.person_method).to be_nil

    # Negative control: the identity really is reachable from the controller, so an
    # empty result means it was not collected rather than never having been there.
    expect(controller.current_user.id).to eq(person_canary)
  end

  # The scrub_fields matcher is unanchored (Scrubbers::Params#build_fields_regex),
  # so `sub`/`sid` match any key containing those letters. That is deliberate — see
  # config/initializers/rollbar.rb — but it makes over-redaction silent. This pins
  # the real keys from every live Rollbar.* call site so a colliding key added later
  # fails here instead of quietly destroying triage context in production.
  describe "the real keys sent by live Rollbar call sites" do
    # Every extra-hash key passed by the Rollbar.* call sites in app/ and lib/.
    let(:live_call_site_keys) do
      {
        # ingest_controller, otel_controller
        component: "ingest",
        stage: "temporal_start",
        organization_id: "org-CANARY714",
        reason: "temporal_unavailable",
        error_class: "Temporal::Error",
        tool_name: "claude_code",
        count: 5,
        batch_size: 100,
        # jwt_auth, keycloak_auth_service, jwt_verifier
        context: "jwt_auth_unexpected",
        attempts: 2,
        # auto_membership_service
        project_id: "proj-CANARY714",
        tool_event_id: "evt-CANARY714",
        # ingest metadata
        subproduct: "analytics"
      }
    end
    let(:scrubbed_extra) do
      item = Rollbar.notifier.send(
        :build_item, "error", "AIX-714 live-key probe", nil, live_call_site_keys, nil, false
      )
      item.payload.dig("data", :body, :message, :extra)
    end

    it "preserves every one of them" do
      expect(scrubbed_extra).to eq(live_call_site_keys)
    end

    it "still redacts the identifiers the ticket names" do
      item = Rollbar.notifier.send(
        :build_item, "error", "AIX-714 redaction probe", nil,
        { user_id: "CANARY714-user-id", email: "CANARY714@example.com", organization_id: "org-keep" },
        nil, false
      )
      extra = item.payload.dig("data", :body, :message, :extra)

      expect(extra.fetch(:user_id)).to eq("******")
      expect(extra.fetch(:email)).to eq("******")
      expect(extra.fetch(:organization_id)).to eq("org-keep")
    end
  end
end
