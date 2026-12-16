# frozen_string_literal: true

require "rails_helper"
require "rack/mock"
require "rollbar/plugins/rails/controller_methods"
require "rollbar/plugins/sidekiq/plugin"
require "rollbar/request_data_extractor"

RSpec.describe "Rollbar privacy at synchronous HTTP transport" do
  let(:person_canary) { "CANARY714-PERSON-uuid" }
  let(:email_canary) { "CANARY714-EMAIL@example.com" }
  let(:description_canary) { "CANARY714-caller-description" }
  let(:full_ip) { "203.0.113.42" }
  let(:filtered) { "[FILTERED]" }
  let(:captured_posts) { [] }
  let(:protected_headers) do
    {
      "HTTP_FORWARDED" => [ "Forwarded", "for=203.0.113.43" ],
      "HTTP_CLIENT_IP" => [ "Client-Ip", "203.0.113.44" ],
      "HTTP_TRUE_CLIENT_IP" => [ "True-Client-Ip", "203.0.113.45" ],
      "HTTP_X_CLIENT_IP" => [ "X-Client-Ip", "203.0.113.46" ],
      "HTTP_X_CLUSTER_CLIENT_IP" => [ "X-Cluster-Client-Ip", "203.0.113.47" ],
      "HTTP_FASTLY_CLIENT_IP" => [ "Fastly-Client-Ip", "203.0.113.48" ],
      "HTTP_FLY_CLIENT_IP" => [ "Fly-Client-Ip", "203.0.113.49" ],
      "HTTP_X_FORWARDED_FOR" => [ "X-Forwarded-For", "203.0.113.50" ],
      "HTTP_X_REAL_IP" => [ "X-Real-Ip", "203.0.113.51" ],
      "HTTP_CF_CONNECTING_IP" => [ "Cf-Connecting-Ip", "203.0.113.52" ],
      "HTTP_X_WEBHOOK_SECRET" => [ "X-Webhook-Secret", "CANARY714-webhook-secret" ]
    }
  end

  around do |example|
    notifier = Rollbar.notifier
    original_configuration = notifier.configuration
    original_last_report = Rollbar.last_report
    test_configuration = original_configuration.clone

    notifier.configuration = test_configuration
    test_configuration.access_token = "ROLLBAR-TEST-TOKEN"
    test_configuration.enabled = true
    test_configuration.transmit = true
    test_configuration.use_async = false
    test_configuration.endpoint = Rollbar::Configuration::DEFAULT_ENDPOINT

    stub_request(:post, test_configuration.endpoint).to_return do |request|
      captured_posts << request.body
      {
        status: 200,
        body: '{"err":0,"result":{"uuid":"AIX-714"}}',
        headers: { "Content-Type" => "application/json" }
      }
    end

    example.run
  ensure
    notifier.configuration = original_configuration
    Rollbar.last_report = original_last_report
    Rollbar.reset_notifier!
  end

  def transmitted_payload
    expect(captured_posts.size).to eq(1)

    JSON.parse(captured_posts.fetch(0))
  end

  def report_sidekiq_exception(job, message: "No user for email: #{email_canary}")
    exception = RuntimeError.new(message)
    exception.set_backtrace([ "app/jobs/example_job.rb:42:in 'perform'" ])

    Rollbar::Sidekiq.handle_exception(job, exception)
  end

  def transform_index_for
    Rollbar.configuration.transform.index do |transform|
      payload = {
        "data" => {
          body: { trace: { exception: { message: "probe" } } },
          request: {
            url: "https://example.test/api/v1/webhooks/openrouter_traces/#{"a" * 64}"
          }
        }
      }
      yield(payload, transform)
    end
  end

  it "removes request identity, full IP, fields, headers, and exception text from the POST" do
    extractor = Object.new.extend(Rollbar::RequestDataExtractor)
    current_user = Struct.new(:id).new(person_canary)
    controller = Class.new do
      include Rollbar::Rails::ControllerMethods

      attr_reader :current_user

      def initialize(user)
        @current_user = user
      end
    end.new(current_user)
    request_params = {
      email: email_canary,
      webhook_token: "CANARY714-webhook-token",
      user_id: "CANARY714-user-id",
      sub: "CANARY714-sub",
      jti: "CANARY714-jti",
      sid: "CANARY714-sid",
      subproduct: "analytics",
      tool_name: "claude_code",
      project_name: "privacy-hardening"
    }
    env = Rack::MockRequest.env_for(
      "https://example.test/api/v1/test",
      method: "POST",
      input: request_params.to_json,
      "CONTENT_TYPE" => "application/json",
      "REMOTE_ADDR" => full_ip,
      **protected_headers.transform_values(&:last)
    )
    env["action_controller.instance"] = controller
    env["action_dispatch.parameter_filter"] = []
    exception = RuntimeError.new("No user for email: #{email_canary}")
    exception.set_backtrace([ "app/controllers/api/v1/test_controller.rb:14:in 'show'" ])

    Rollbar.scoped(
      request: proc { extractor.extract_request_data_from_rack(env) },
      person: proc { extractor.extract_person_data_from_controller(env) }
    ) do
      Rollbar.error(exception, description_canary)
    end

    payload = transmitted_payload
    serialized = payload.to_json
    exception_data = payload.dig("data", "body", "trace", "exception")

    expect(serialized).not_to include(
      person_canary,
      email_canary,
      description_canary,
      full_ip,
      "CANARY714-webhook-token",
      "CANARY714-user-id",
      "CANARY714-sub",
      "CANARY714-jti",
      "CANARY714-sid",
      *protected_headers.values.map(&:last)
    )
    expect(payload.dig("data", "request", "user_ip")).to eq("203.0.113.0")
    expect(payload.fetch("data")).not_to have_key("person")
    expect(exception_data.fetch("class")).to eq("RuntimeError")
    expect(exception_data.fetch("message")).to eq(filtered)
    expect(exception_data.fetch("description")).to eq(filtered)
    expect(payload.dig("data", "body", "trace", "frames")).not_to be_empty
    expect(serialized).to include("analytics", "claude_code", "privacy-hardening")

    expect(controller.current_user.id).to eq(person_canary)

    expect(env["REMOTE_ADDR"]).to eq(full_ip)

    expect(request_params.to_json).to include(
      email_canary,
      "CANARY714-webhook-token",
      "CANARY714-user-id",
      "CANARY714-sub",
      "CANARY714-jti",
      "CANARY714-sid"
    )
    protected_headers.each { |header, (_normalized, value)| expect(env[header]).to eq(value) }
    protected_headers.each do |_header, (normalized, value)|
      expect(payload.dig("data", "request", "headers", normalized)).to eq("******")
      expect(serialized).not_to include(value)
    end
    observed_body = JSON.parse(payload.dig("data", "request", "body"))
    observed_headers = payload.dig("data", "request", "headers")
    sensitive_output_values = request_params.except(:subproduct, :tool_name, :project_name).values +
      protected_headers.values.map(&:last)

    expect(exception.message).to include(email_canary)
    expect(description_canary).to include("caller-description")
  end

  it "runs the privacy sanitizer before the credential path scrubber" do
    privacy_index = transform_index_for do |payload, transform|
      transform.call(payload: payload)
      payload.dig("data", :body, :trace, :exception, :message) == filtered
    end
    path_index = transform_index_for do |payload, transform|
      transform.call(payload: payload)
      payload.dig("data", :request, :url).include?(RollbarCredentialPathScrubber::PLACEHOLDER)
    end

    expect(privacy_index).to be < path_index
  end

  it "filters duplicate parent branches in the captured POST JSON" do
    canary = "CANARY714-duplicate-parent-transport"
    sanitizer_index = transform_index_for do |payload, transform|
      transform.call(payload: payload)
      payload.dig("data", :body, :trace, :exception, :message) == filtered
    end
    Rollbar.configuration.transform.insert(sanitizer_index, proc do |options|
      data = options.fetch(:payload).fetch("data")
      data[:body] = {
        trace: { exception: { message: canary, description: canary } },
        "trace" => { "exception" => { "message" => canary, "description" => canary } }
      }
      data["body"] = {
        trace_chain: [ { exception: { message: canary, description: canary } } ]
      }
      data[:request] = {
        params: { args: [ canary ] },
        "params" => { "args" => [ canary ] }
      }
      data["request"] = { params: { args: [ canary ] } }
      data[:person] = { id: canary }
      data["person"] = { "id" => canary }
    end)

    Rollbar.error(RuntimeError.new(canary))

    expect(captured_posts.fetch(0)).not_to include(canary)
    expect(transmitted_payload.fetch("data")).not_to have_key("person")
  end

  it "still filters privacy fields when the later path scrubber raises" do
    canary = "CANARY714-earlier-handler-order"
    allow(RollbarCredentialPathScrubber).to receive(:call).and_raise("AIX-716 path scrubber failure")

    Rollbar.error(RuntimeError.new(canary))

    payload = transmitted_payload
    expect(payload.to_json).not_to include(canary)
    expect(payload.dig("data", "body", "trace", "exception", "message")).to eq(filtered)
  end

  it "anonymizes an IPv6 address in the real POST" do
    full_ipv6 = "2001:db8:abcd:1234:5678:90ab:cdef:7140"
    env = Rack::MockRequest.env_for(
      "https://example.test/api/v1/test",
      "REMOTE_ADDR" => full_ipv6
    )
    env["action_dispatch.parameter_filter"] = []
    extractor = Object.new.extend(Rollbar::RequestDataExtractor)

    Rollbar.scoped(request: proc { extractor.extract_request_data_from_rack(env) }) do
      Rollbar.error(RuntimeError.new("IPv6 transport probe"))
    end

    payload = transmitted_payload
    serialized = payload.to_json

    expect(payload.dig("data", "request", "user_ip")).to eq("2001:db8:abcd::")
    expect(serialized).not_to include(full_ipv6)

    expect(env["REMOTE_ADDR"]).to eq(full_ipv6)
  end

  it "filters native NotificationDispatchJob args in the real Sidekiq POST" do
    job = {
      "class" => "NotificationDispatchJob",
      "queue" => "alerts",
      "args" => [
        714,
        "cost_alert",
        { "user_id" => person_canary, "type" => "personal_cost_threshold" },
        person_canary
      ],
      "jid" => "jid-notification-714",
      "retry" => false,
      "retry_count" => 0
    }

    raw_scope = Rollbar::Sidekiq.job_scope(job)
    expect(raw_scope.dig(:request, :params).to_json).to include(person_canary)

    report_sidekiq_exception(job)

    payload = transmitted_payload
    serialized = payload.to_json
    params = payload.dig("data", "request", "params")
    exception_data = payload.dig("data", "body", "trace", "exception")

    expect(serialized).not_to include(person_canary, email_canary)
    expect(params.fetch("args")).to eq([ filtered, filtered, filtered, filtered ])
    expect(params).to include(
      "class" => "NotificationDispatchJob",
      "queue" => "alerts",
      "jid" => "jid-notification-714",
      "retry" => false,
      "retry_count" => 0
    )
    expect(exception_data.fetch("class")).to eq("RuntimeError")
    expect(exception_data.fetch("message")).to eq(filtered)
    expect(payload.dig("data", "body", "trace", "frames")).not_to be_empty
  end

  it "preserves native no-arg PersonalThresholdEvaluationJob metadata" do
    job = {
      "class" => "PersonalThresholdEvaluationJob",
      "queue" => "alerts",
      "args" => [],
      "jid" => "jid-threshold-714",
      "retry" => false
    }

    raw_scope = Rollbar::Sidekiq.job_scope(job)
    expect(raw_scope.dig(:request, :params, "args")).to eq([])

    report_sidekiq_exception(job)

    payload = transmitted_payload
    params = payload.dig("data", "request", "params")

    expect(params).to include(
      "class" => "PersonalThresholdEvaluationJob",
      "queue" => "alerts",
      "args" => [],
      "jid" => "jid-threshold-714",
      "retry" => false
    )
    expect(payload.dig("data", "body", "trace", "exception", "class")).to eq("RuntimeError")
    expect(payload.dig("data", "body", "trace", "exception", "message")).to eq(filtered)
  end

  it "filters ActiveJob JobWrapper IDs and nested webhook payload from the real POST" do
    serialized_job = GithubSyncJob.new(
      "CANARY714-connector-id",
      "webhook",
      {
        event_type: "push",
        raw_key: "CANARY714-raw-key",
        delivery_id: "CANARY714-delivery-id",
        payload: {
          sender: { email: "CANARY714-WEBHOOK@example.com" },
          private_user_login: "CANARY714-private-user-login",
          installation_id: "CANARY714-installation-id"
        }
      }
    ).serialize
    job = {
      "class" => "ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper",
      "wrapped" => "GithubSyncJob",
      "queue" => "connectors",
      "args" => [ serialized_job ],
      "jid" => "jid-job-wrapper-714",
      "retry" => false
    }

    expect(job.fetch("args").size).to eq(1)
    expect(job.dig("args", 0, "job_class")).to eq("GithubSyncJob")

    raw_scope = Rollbar::Sidekiq.job_scope(job)
    expect(raw_scope.dig(:request, :params).to_json).to include(
      "CANARY714-connector-id",
      "CANARY714-delivery-id",
      "CANARY714-private-user-login"
    )

    report_sidekiq_exception(job)

    payload = transmitted_payload
    serialized = payload.to_json
    params = payload.dig("data", "request", "params")

    expect(serialized).not_to include("CANARY714")
    expect(params.fetch("args")).to eq([ filtered ])
    expect(params).to include(
      "class" => "ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper",
      "wrapped" => "GithubSyncJob",
      "queue" => "connectors",
      "jid" => "jid-job-wrapper-714",
      "retry" => false
    )
    expect(payload.dig("data", "body", "trace", "exception", "class")).to eq("RuntimeError")
    expect(payload.dig("data", "body", "trace", "exception", "message")).to eq(filtered)
  end

  # A String first argument makes rollbar-gem build body.message (item.rb:272-278)
  # instead of body.trace, and RollbarPrivacySanitizer walks only :trace and
  # :trace_chain — so anything in the extra hash of a string report is egressed
  # verbatim. IngestController#log_fallback! is the one live call site that had
  # exception text in that hash; it now routes it through `log_only`, which the
  # Rollbar arm never receives.
  it "keeps IngestController fallback exception text off the wire but in the local log" do
    controller = Api::V1::IngestController.new
    logged = []
    allow(Rails.logger).to receive(:warn) { |line| logged << line }

    controller.send(
      :log_fallback!,
      reason: "temporal_unavailable",
      organization_id: "org-CANARY714-safe",
      error_class: "Temporal::Error",
      log_only: { message: "connect failed for #{email_canary}" }
    )

    payload = transmitted_payload
    serialized = payload.to_json
    extra = payload.dig("data", "body", "message", "extra")

    # The leak: the caller's exception text must not reach Rollbar at all.
    expect(serialized).not_to include(email_canary)
    expect(extra).not_to have_key("message")

    # Triage context on the same report is retained.
    expect(payload.dig("data", "body", "message", "body")).to eq("Ingest fallback taken")
    expect(extra).to include(
      "reason" => "temporal_unavailable",
      "organization_id" => "org-CANARY714-safe",
      "error_class" => "Temporal::Error"
    )

    # Negative control: the message really was supplied, and it is still written
    # to the local structured log, which never leaves the host.
    expect(logged.join).to include(email_canary)
  end

  it "replaces the payload with a minimal safe report after an unexpected sanitizer error" do
    canary = "CANARY714-hostile-transport-payload"
    hostile_request = Class.new(Hash) do
      define_method(:key?) do |key|
        raise "unexpected sanitizer failure" if key == :params

        super(key)
      end
    end.new
    hostile_request["payload"] = canary

    transforms = Rollbar.configuration.transform
    sanitizer_index = transform_index_for do |payload, transform|
      transform.call(payload: payload)
      payload.dig("data", :body, :trace, :exception, :message) == filtered
    end
    transforms.insert(sanitizer_index, proc do |options|
      data = options.fetch(:payload).fetch("data")
      data[:request] = hostile_request
      data[:person] = { id: canary }
      data[:custom] = { secret: canary }
    end)

    Rollbar.error(RuntimeError.new(canary))

    payload = transmitted_payload

    expect(payload.to_json).not_to include(canary)
    expect(payload.dig("data", "body", "message", "body")).to eq(filtered)
    expect(payload.fetch("data")).not_to include("request", "person", "custom")

    expect(hostile_request["payload"]).to eq(canary)
  end
end
