# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvents::PackageOtlpDedupMatcher do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  def otlp_event(request_id: nil, user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current)
    create(:tool_event, :completion,
           organization: organization, user: user, tool_name: "claude_code",
           model: model, occurred_at: occurred_at,
           ingest_channel: "otlp",
           metadata: { "otel_event_name" => "api_request", "request_id" => request_id }.compact)
  end

  def package_event(request_ids: [], user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current, ingest_channel: nil)
    create(:tool_event,
           organization: organization, user: user, tool_name: "claude_code",
           model: model, occurred_at: occurred_at,
           ingest_channel: ingest_channel || "package",
           metadata: { "session_id" => "sess:#{SecureRandom.uuid}", "request_ids" => request_ids })
  end

  describe ".call — canonical columns (AIX-776)" do
    def v2_event(channel:, prompt_id: nil, **extra)
      create(:tool_event, :completion, organization: organization, tool_name: "claude_code",
                                       model: "claude-sonnet-4-6", schema_version: "v2",
                                       ingest_channel: channel, prompt_id: prompt_id, **extra)
    end

    it "matches a v2 OTLP event to a v2 package event through the prompt_id column" do
      package = v2_event(channel: "package", prompt_id: "p-9")
      otlp = v2_event(channel: "otlp", prompt_id: "p-9", metadata: { "otel_event_name" => "api_request" })
      otlp.update_columns(event_type: "api_request")

      result = described_class.call(otlp.reload)

      expect(result.matched_event).to eq(package)
      expect(result.method).to eq("deterministic_prompt_id")
    end

    it "never offers an OTLP-channel row as a package candidate" do
      v2_event(channel: "otlp", prompt_id: "p-9")
      otlp = v2_event(channel: "otlp", prompt_id: "p-9")
      otlp.update_columns(event_type: "api_request")

      expect(described_class.call(otlp.reload).matched_event).to be_nil
    end
  end

  describe ".call" do
    context "deterministic join (request_id)" do
      it "matches on a single shared request_id with full confidence" do
        pkg_event = package_event(request_ids: [ "req_011Cabc" ])
        event = otlp_event(request_id: "req_011Cabc")

        result = described_class.call(event)

        expect(result.matched_event).to eq(pkg_event)
        expect(result.confidence).to eq(1.0)
        expect(result.method).to eq("deterministic_request_id")
      end

      it "matches when the package event's ingest_channel is explicitly 'package' (not just absent)" do
        pkg_event = package_event(request_ids: [ "req_011Cabc" ], ingest_channel: "package")
        event = otlp_event(request_id: "req_011Cabc")

        result = described_class.call(event)

        expect(result.matched_event).to eq(pkg_event)
      end

      it "matches each of two OTLP events independently against the same multi-invocation turn" do
        pkg_event = package_event(request_ids: [ "req_011Cfirst", "req_011Csecond" ])
        event_1 = otlp_event(request_id: "req_011Cfirst")
        event_2 = otlp_event(request_id: "req_011Csecond")

        result_1 = described_class.call(event_1)
        result_2 = described_class.call(event_2)

        expect(result_1.matched_event).to eq(pkg_event)
        expect(result_2.matched_event).to eq(pkg_event)
        expect(result_1.method).to eq("deterministic_request_id")
        expect(result_2.method).to eq("deterministic_request_id")
      end

      it "does not match when the request_id isn't present in any package event's request_ids" do
        package_event(request_ids: [ "req_011Cother" ])
        event = otlp_event(request_id: "req_011Cunmatched")

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
        expect(result.confidence).to eq(0.0)
      end

      it "skips as ambiguous (does not guess) when more than one package event shares the request_id" do
        package_event(request_ids: [ "req_011Cdup" ])
        package_event(request_ids: [ "req_011Cdup" ])
        event = otlp_event(request_id: "req_011Cdup")

        expect(Rails.logger).to receive(:warn).with(/skipping as ambiguous/)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "does not cross organizations" do
        other_org = create(:organization)
        create(:tool_event, organization: other_org, tool_name: "claude_code",
                             metadata: { "session_id" => "sess:x", "request_ids" => [ "req_011Cabc" ] })
        event = otlp_event(request_id: "req_011Cabc")

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "never matches another OTLP-channel event as its own package counterpart" do
        create(:tool_event, :completion, organization: organization, tool_name: "claude_code",
                                          ingest_channel: "otlp", metadata: { "request_id" => "req_011Cabc" })
        event = otlp_event(request_id: "req_011Cabc")

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end
    end

    context "deterministic join (prompt_id)" do
      def otlp_api_request(prompt_id: nil, user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current, event_type: "api_request")
        create(:tool_event, :completion,
               organization: organization, user: user, tool_name: "claude_code", event_type: event_type,
               model: model, occurred_at: occurred_at,
               ingest_channel: "otlp", prompt_id: prompt_id, metadata: { "otel_event_name" => event_type }.compact)
      end

      def package_turn(prompt_id: nil, user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current)
        create(:tool_event,
               organization: organization, user: user, tool_name: "claude_code",
               model: model, occurred_at: occurred_at,
               prompt_id: prompt_id, metadata: { "session_id" => "sess:#{SecureRandom.uuid}" })
      end

      it "matches on a shared prompt_id + model with full confidence" do
        pkg_event = package_turn(prompt_id: "prompt-abc", model: "claude-sonnet-4-6")
        event = otlp_api_request(prompt_id: "prompt-abc", model: "claude-sonnet-4-6")

        result = described_class.call(event)

        expect(result.matched_event).to eq(pkg_event)
        expect(result.confidence).to eq(1.0)
        expect(result.method).to eq("deterministic_prompt_id")
      end

      it "does not match via prompt_id when the otlp event is not an api_request (regression: api_error normalizes to event_type 'other', carries model+prompt.id but no cost)" do
        package_turn(prompt_id: "prompt-abc", model: "claude-sonnet-4-6")
        event = otlp_api_request(prompt_id: "prompt-abc", model: "claude-sonnet-4-6", event_type: "other")

        result = described_class.call(event)

        expect(result.method).not_to eq("deterministic_prompt_id")
      end

      it "does not match when the model differs, even with the same prompt_id (background side-call on a different model)" do
        package_turn(prompt_id: "prompt-abc", model: "claude-sonnet-4-6")
        event = otlp_api_request(prompt_id: "prompt-abc", model: "claude-haiku-4-5")

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "skips as ambiguous when more than one package event shares the prompt_id + model" do
        package_turn(prompt_id: "prompt-dup", model: "claude-sonnet-4-6")
        package_turn(prompt_id: "prompt-dup", model: "claude-sonnet-4-6")
        event = otlp_api_request(prompt_id: "prompt-dup", model: "claude-sonnet-4-6")

        expect(Rails.logger).to receive(:warn).with(/skipping as ambiguous/)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "does not match when the otlp event has no prompt.id" do
        package_turn(prompt_id: "prompt-abc", model: "claude-sonnet-4-6")
        event = otlp_api_request(prompt_id: nil, model: "claude-sonnet-4-6")

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "prefers deterministic_match (request_id) over prompt_id_match when both are independently applicable" do
        pkg_event = create(:tool_event,
                            organization: organization, tool_name: "claude_code", model: "claude-sonnet-4-6",
                            metadata: { "session_id" => "sess:#{SecureRandom.uuid}",
                                        "request_ids" => [ "req_011Cabc" ], "prompt_id" => "prompt-abc" })
        event = create(:tool_event, :completion,
                        organization: organization, tool_name: "claude_code", event_type: "api_request",
                        model: "claude-sonnet-4-6",
                        metadata: { "ingest_channel" => "otlp", "otel_event_name" => "api_request",
                                    "request_id" => "req_011Cabc", "prompt.id" => "prompt-abc" })

        result = described_class.call(event)

        expect(result.matched_event).to eq(pkg_event)
        expect(result.method).to eq("deterministic_request_id")
      end
    end

    context "fuzzy fallback (no request_id)" do
      it "matches the single same-user/model candidate inside the time window" do
        now = Time.current
        pkg_event = package_event(user: user, model: "claude-sonnet-4-6", occurred_at: now)
        event = otlp_event(user: user, model: "claude-sonnet-4-6", occurred_at: now + 10.seconds)

        result = described_class.call(event)

        expect(result.matched_event).to eq(pkg_event)
        expect(result.method).to eq("fuzzy")
        expect(result.confidence).to be_between(0.0, 1.0).exclusive
      end

      it "does not match when two candidates exist inside the window (ambiguous)" do
        now = Time.current
        package_event(user: user, model: "claude-sonnet-4-6", occurred_at: now)
        package_event(user: user, model: "claude-sonnet-4-6", occurred_at: now + 5.seconds)
        event = otlp_event(user: user, model: "claude-sonnet-4-6", occurred_at: now + 10.seconds)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
        expect(result.confidence).to eq(0.0)
      end

      it "does not match when zero candidates exist inside the window" do
        event = otlp_event(user: user, model: "claude-sonnet-4-6", occurred_at: Time.current)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
        expect(result.confidence).to eq(0.0)
      end

      it "excludes a candidate just outside the window boundary" do
        now = Time.current
        package_event(user: user, model: "claude-sonnet-4-6", occurred_at: now - described_class::WINDOW - 1.second)
        event = otlp_event(user: user, model: "claude-sonnet-4-6", occurred_at: now)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "is skipped entirely (never attempted) when the OTLP event has no user_id" do
        package_event(user: user, model: "claude-sonnet-4-6", occurred_at: Time.current)
        event = otlp_event(user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "does not match a different model even with the same user and timestamp" do
        package_event(user: user, model: "claude-opus-4-8", occurred_at: Time.current)
        event = otlp_event(user: user, model: "claude-sonnet-4-6", occurred_at: Time.current)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end
    end
  end
end
