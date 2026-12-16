# frozen_string_literal: true

require "rails_helper"

RSpec.describe "RollbarPrivacySanitizer" do
  let(:filtered) { "[FILTERED]" }
  let(:person_canary) { "CANARY714-PERSON-uuid" }
  def sanitize(payload, payload_key: :payload)
    RollbarPrivacySanitizer.call(payload_key => payload)
  end

  def payload_with_job(job, extra_data = {})
    {
      "data" => {
        body: {
          trace: {
            exception: {
              class: "RuntimeError",
              message: "No user for email: CANARY714-EMAIL@example.com"
            },
            frames: [ { filename: "app/jobs/example_job.rb", lineno: 12 } ]
          }
        },
        request: { params: job }
      }.merge(extra_data)
    }
  end

  describe "exception messages" do
    it "filters trace and trace_chain messages while preserving class and backtrace" do
      payload = {
        data: {
          "body" => {
            trace: {
              "exception" => {
                class: "UserSyncError",
                "message" => "No user for email: CANARY714-EMAIL@example.com",
                message: "CANARY714-symbol-message",
                description: "CANARY714-symbol-description",
                "description" => "CANARY714-string-description"
              },
              frames: [ { filename: "app/services/user_sync_service.rb", lineno: 42 } ]
            },
            "trace_chain" => [
              {
                exception: {
                  "class" => "RuntimeError",
                  message: "CANARY714-chain-message",
                  "description" => "CANARY714-chain-description"
                },
                frames: [ { filename: "app/models/user.rb", lineno: 7 } ]
              }
            ]
          }
        }
      }
      original_trace_frames = payload.dig(:data, "body", :trace, :frames)
      original_chain_frames = payload.dig(:data, "body", "trace_chain", 0, :frames)
      source_values = [
        "CANARY714-EMAIL@example.com",
        "CANARY714-symbol-message",
        "CANARY714-symbol-description",
        "CANARY714-string-description",
        "CANARY714-chain-message",
        "CANARY714-chain-description"
      ]
      source_canary_present = source_values.all? { |value| payload.to_json.include?(value) }

      expect(source_canary_present).to be(true)

      sanitize(payload, payload_key: "payload")

      expect(payload.dig(:data, "body", :trace, "exception", "message")).to eq(filtered)
      expect(payload.dig(:data, "body", :trace, "exception", :message)).to eq(filtered)
      expect(payload.dig(:data, "body", :trace, "exception", :description)).to eq(filtered)
      expect(payload.dig(:data, "body", :trace, "exception", "description")).to eq(filtered)
      expect(payload.dig(:data, "body", "trace_chain", 0, :exception, :message)).to eq(filtered)
      expect(payload.dig(:data, "body", "trace_chain", 0, :exception, "description")).to eq(filtered)
      expect(payload.dig(:data, "body", :trace, "exception", :class)).to eq("UserSyncError")
      expect(payload.dig(:data, "body", "trace_chain", 0, :exception, "class")).to eq("RuntimeError")
      expect(payload.dig(:data, "body", :trace, :frames)).to eq(original_trace_frames)
      expect(payload.dig(:data, "body", "trace_chain", 0, :frames)).to eq(original_chain_frames)
      expect(payload.to_json).not_to include("CANARY714")

      expect(source_canary_present).to be(true)
    end
  end

  it "removes symbol- and string-keyed person nodes entirely" do
    payload = {
      "data" => {
        person: { id: person_canary },
        "person" => { "id" => "CANARY714-second-person" }
      }
    }

    sanitize(payload)

    expect(payload.fetch("data").keys).not_to include(:person, "person")
    expect(payload.to_json).not_to include("CANARY714")
  end

  it "sanitizes every duplicate symbol- and string-keyed parent branch" do
    symbol_args = [ "CANARY714-symbol-args" ]
    duplicate_params_args = [ "CANARY714-duplicate-params-args" ]
    string_args = [ "CANARY714-string-args" ]
    payload = {
      data: {
        person: { id: "CANARY714-symbol-person" },
        body: {
          trace: {
            exception: {
              message: "CANARY714-symbol-message",
              description: "CANARY714-symbol-description"
            }
          },
          "trace" => {
            "exception" => {
              "message" => "CANARY714-string-message",
              "description" => "CANARY714-string-description"
            }
          }
        },
        "body" => {
          trace_chain: [
            { exception: { message: "CANARY714-symbol-chain", description: "CANARY714-symbol-chain-description" } }
          ],
          "trace_chain" => [
            {
              "exception" => {
                "message" => "CANARY714-string-chain",
                "description" => "CANARY714-string-chain-description"
              }
            }
          ]
        },
        request: {
          params: { args: symbol_args },
          "params" => { "args" => duplicate_params_args }
        },
        "request" => { "params" => { "args" => string_args } }
      },
      "data" => {
        "person" => { "id" => "CANARY714-string-person" },
        body: {
          trace: {
            exception: {
              message: "CANARY714-second-data-message",
              description: "CANARY714-second-data-description"
            }
          }
        }
      }
    }

    sanitize(payload)

    expect(payload.fetch(:data).keys).not_to include(:person, "person")
    expect(payload.fetch("data").keys).not_to include(:person, "person")
    expect(symbol_args).to eq([ filtered ])
    expect(duplicate_params_args).to eq([ filtered ])
    expect(string_args).to eq([ filtered ])
    expect(payload.to_json).not_to include("CANARY714")
  end

  describe "Sidekiq args" do
    it "filters every native OpenrouterTraceJob argument value" do
      job = {
        "class" => "OpenrouterTraceJob",
        "queue" => "default",
        "args" => [ "CANARY714-arg", 42, { "token" => "CANARY714-jwt" } ],
        "jid" => "jid-openrouter-714",
        "retry" => true
      }
      payload = payload_with_job(job)

      expect(payload.to_json).to include("CANARY714-arg", "CANARY714-jwt")

      sanitize(payload)

      expect(job["args"]).to eq([ filtered, filtered, filtered ])
      expect(job).to include(
        "class" => "OpenrouterTraceJob",
        "queue" => "default",
        "jid" => "jid-openrouter-714",
        "retry" => true
      )
      expect(payload.to_json).not_to include("CANARY714-arg", "CANARY714-jwt")
    end

    it "filters the native NotificationDispatchJob four-argument message" do
      job = {
        class: "NotificationDispatchJob",
        queue: "alerts",
        args: [
          714,
          "cost_alert",
          { "user_id" => person_canary, "type" => "personal_cost_threshold" },
          person_canary
        ],
        jid: "jid-notification-714",
        retry: false
      }
      payload = payload_with_job(job)

      expect(payload.to_json).to include(person_canary)

      sanitize(payload)

      expect(job[:args]).to eq([ filtered, filtered, filtered, filtered ])
      expect(job).to include(
        class: "NotificationDispatchJob",
        queue: "alerts",
        jid: "jid-notification-714",
        retry: false
      )
      expect(payload.to_json).not_to include(person_canary)
    end

    it "leaves a no-argument PersonalThresholdEvaluationJob safe" do
      job = {
        "class" => "PersonalThresholdEvaluationJob",
        "queue" => "alerts",
        "args" => [],
        "jid" => "jid-threshold-714",
        "retry" => false
      }
      payload = payload_with_job(job)

      expect { sanitize(payload) }.not_to raise_error
      expect(job).to eq(
        "class" => "PersonalThresholdEvaluationJob",
        "queue" => "alerts",
        "args" => [],
        "jid" => "jid-threshold-714",
        "retry" => false
      )
    end

    it "filters ActiveJob JobWrapper IDs and a nested webhook payload canary" do
      job = {
        "class" => "ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper",
        "wrapped" => "GithubSyncJob",
        "queue" => "connectors",
        "args" => [
          "CANARY714-connector-id",
          "webhook",
          {
            "event_type" => "push",
            "raw_key" => "CANARY714-raw-key",
            "delivery_id" => "CANARY714-delivery-id",
            "payload" => {
              "sender" => { "email" => "CANARY714-WEBHOOK@example.com" },
              "private_user_login" => "CANARY714-private-user-login",
              "installation_id" => "CANARY714-installation-id"
            }
          }
        ],
        "jid" => "jid-job-wrapper-714",
        "retry" => false
      }
      payload = payload_with_job(job)

      expect(payload.to_json).to include(
        "CANARY714-connector-id",
        "CANARY714-delivery-id",
        "CANARY714-private-user-login"
      )

      sanitize(payload)

      expect(job["args"]).to eq([ filtered, filtered, filtered ])
      expect(job).to include(
        "class" => "ActiveJob::QueueAdapters::SidekiqAdapter::JobWrapper",
        "wrapped" => "GithubSyncJob",
        "queue" => "connectors",
        "jid" => "jid-job-wrapper-714",
        "retry" => false
      )
      expect(payload.to_json).not_to include("CANARY714")
    end

    it "preserves OTLP correlation metadata outside args" do
      job = {
        "class" => "PackageOtlpDedupJob",
        "queue" => "default",
        "args" => [ "CANARY714-package-id" ],
        "jid" => "jid-otlp-714",
        "retry" => false
      }
      correlation = {
        otlp: {
          organization_id: "safe-org-714",
          project_id: "safe-project-714",
          trace_id: "safe-trace-714"
        }
      }
      payload = payload_with_job(job, correlation)

      sanitize(payload)

      expect(job["args"]).to eq([ filtered ])
      expect(payload.dig("data", :otlp)).to eq(correlation.fetch(:otlp))
    end
  end

  describe "malformed input safety" do
    [
      [ "nil options", nil ],
      [ "empty options", {} ],
      [ "non-Hash payload", { payload: "boom" } ],
      [ "missing data", { payload: {} } ],
      [ "non-Hash data", { payload: { data: "boom" } } ],
      [ "non-Hash body", { payload: { data: { body: "boom" } } } ],
      [ "non-Hash trace", { payload: { data: { body: { trace: "boom" } } } } ],
      [ "mixed trace_chain", { payload: { data: { body: { trace_chain: [ nil, "boom", {} ] } } } } ],
      [ "non-Hash request", { payload: { data: { request: "boom" } } } ],
      [ "non-Hash params", { payload: { data: { request: { params: "boom" } } } } ],
      [ "non-Array args", { payload: { data: { request: { params: { args: "boom" } } } } } ]
    ].each do |description, options|
      it "does not raise for #{description}" do
        expect { RollbarPrivacySanitizer.call(options) }.not_to raise_error
      end
    end

    it "leaves a plain malformed payload unchanged when it has no sensitive nodes" do
      payload = { "data" => { "body" => "malformed", "request" => nil } }
      original = payload.deep_dup

      sanitize(payload)

      expect(payload).to eq(original)
    end

    it "never logs payload contents when a hostile Hash raises" do
      canary = "CANARY714-hostile-payload"
      hostile_payload = Class.new(Hash) do
        define_method(:[]) { |_key| raise canary }
      end.new

      expect(Rails.logger).not_to receive(:error).with(include(canary))
      expect { sanitize(hostile_payload) }.not_to raise_error
    end
  end
end
