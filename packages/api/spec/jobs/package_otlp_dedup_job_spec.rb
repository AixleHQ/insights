# frozen_string_literal: true

require "rails_helper"

RSpec.describe PackageOtlpDedupJob do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  def otlp_event(request_id: nil, user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current,
                 tokens_in: 42, tokens_out: 24, cost_usd: 0.005, organization: self.organization)
    create(:tool_event, :completion,
           organization: organization, user: user, tool_name: "claude_code",
           model: model, occurred_at: occurred_at, tokens_in: tokens_in, tokens_out: tokens_out, cost_usd: cost_usd,
           ingest_channel: "otlp",
           metadata: { "otel_event_name" => "api_request", "request_id" => request_id }.compact)
  end

  def package_event(request_ids: [], user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current,
                     tokens_in: 999, tokens_out: 111, organization: self.organization)
    create(:tool_event,
           organization: organization, user: user, tool_name: "claude_code",
           model: model, occurred_at: occurred_at, tokens_in: tokens_in, tokens_out: tokens_out,
           metadata: { "session_id" => "sess:#{SecureRandom.uuid}", "request_ids" => request_ids })
  end

  describe "#perform" do
    it "processes multiple organizations and rescues a per-org error without aborting the run" do
      other_org = create(:organization)
      otlp_event(organization: organization)
      allow(ToolEvent).to receive(:for_organization).and_call_original
      allow(ToolEvent).to receive(:for_organization).with(organization).and_raise(StandardError, "boom")

      stats = described_class.new.perform(nil)

      expect(stats[:organizations_processed]).to be >= 1
      expect(stats[:errors]).to include(hash_including(organization_id: organization.id, error: "boom"))
      expect(Organization.where(id: other_org.id)).to exist
    end

    context "1:1 deterministic match (OTEL priority — AIX-724/AIX-742)" do
      it "otlp survives with its own fields, the package event is destroyed" do
        pkg_event = package_event(request_ids: [ "req_011Cabc" ], user: user, tokens_in: 999, tokens_out: 111)
        event = otlp_event(request_id: "req_011Cabc", user: user, model: "claude-opus-4-8", tokens_in: 42, tokens_out: 24, cost_usd: 0.005)

        expect {
          described_class.new.perform(organization.id)
        }.to change(ToolEvent, :count).by(-1)

        expect(ToolEvent.where(id: pkg_event.id)).not_to exist
        event.reload
        expect(event.model).to eq("claude-opus-4-8")
        expect(event.tokens_in).to eq(42)
        expect(event.tokens_out).to eq(24)
        expect(event.cost_usd.to_f).to eq(0.005)
        expect(event.metadata["dedup_method"]).to eq("deterministic_request_id")
        expect(event.metadata["dedup_confidence"]).to eq(1.0)
        expect(event.metadata["dedup_checked_at"]).to be_present
      end

      it "carries the package event's session_id/request_ids onto the surviving otlp event" do
        pkg_event = package_event(request_ids: [ "req_011Cabc" ], user: user)
        event = otlp_event(request_id: "req_011Cabc", user: user)
        session_id = pkg_event.metadata["session_id"]

        described_class.new.perform(organization.id)

        event.reload
        expect(event.metadata["session_id"]).to eq(session_id)
        expect(event.metadata["request_ids"]).to eq([ "req_011Cabc" ])
        expect(event.ingest_channel).to eq("otlp")
      end

      it "does not resurrect a re-send of the same package session as a fresh duplicate row" do
        pkg_event = package_event(request_ids: [ "req_011Cabc" ], user: user)
        session_id = pkg_event.metadata["session_id"]
        otlp_event(request_id: "req_011Cabc", user: user)

        described_class.new.perform(organization.id)

        expect {
          ToolEvents::Upsert.call(
            organization_id: organization.id, user_id: user.id, tool_name: "claude_code",
            event_type: "chat", occurred_at: Time.current,
            metadata: { session_id: session_id, request_ids: [ "req_011Cabc", "req_011Cnext" ] }
          )
        }.not_to change(ToolEvent, :count)
      end
    end

    context "1:N deterministic match (a turn with a tool-use round-trip)" do
      it "destroys both matched OTLP rows without overwriting the already-summed tokens/cost" do
        pkg_event = package_event(request_ids: [ "req_011Cfirst", "req_011Csecond" ], user: user, tokens_in: 999, tokens_out: 111)
        event_1 = otlp_event(request_id: "req_011Cfirst", user: user, tokens_in: 10, tokens_out: 5)
        event_2 = otlp_event(request_id: "req_011Csecond", user: user, tokens_in: 20, tokens_out: 8)

        described_class.new.perform(organization.id)

        expect(ToolEvent.where(id: [ event_1.id, event_2.id ])).not_to exist
        pkg_event.reload
        expect(pkg_event.tokens_in).to eq(999)
        expect(pkg_event.tokens_out).to eq(111)
        expect(pkg_event.metadata["dedup_method"]).to eq("deterministic_request_id")
      end
    end

    context "prompt_id deterministic match (OTEL priority via prompt_id, task 11)" do
      def otlp_api_request(prompt_id:, user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current,
                            tokens_in: 42, tokens_out: 24, cost_usd: 0.005, event_type: "api_request",
                            organization: self.organization)
        create(:tool_event, :completion,
               organization: organization, user: user, tool_name: "claude_code", event_type: event_type,
               model: model, occurred_at: occurred_at, tokens_in: tokens_in, tokens_out: tokens_out, cost_usd: cost_usd,
               ingest_channel: "otlp", prompt_id: prompt_id,
               metadata: { "otel_event_name" => event_type })
      end

      def package_turn(prompt_id:, message_ids: [ "msg_1" ], user: nil, model: "claude-sonnet-4-6",
                        occurred_at: Time.current, tokens_in: 999, tokens_out: 111, organization: self.organization)
        create(:tool_event,
               organization: organization, user: user, tool_name: "claude_code",
               model: model, occurred_at: occurred_at, tokens_in: tokens_in, tokens_out: tokens_out,
               prompt_id: prompt_id,
               metadata: { "session_id" => "sess:#{SecureRandom.uuid}", "message_ids" => message_ids })
      end

      it "otlp survives with its own fields when the package turn is single-invocation" do
        pkg_event = package_turn(prompt_id: "prompt-abc", message_ids: [ "msg_1" ], user: user, tokens_in: 999, tokens_out: 111)
        event = otlp_api_request(prompt_id: "prompt-abc", user: user, tokens_in: 42, tokens_out: 24, cost_usd: 0.005)

        expect {
          described_class.new.perform(organization.id)
        }.to change(ToolEvent, :count).by(-1)

        expect(ToolEvent.where(id: pkg_event.id)).not_to exist
        event.reload
        expect(event.tokens_in).to eq(42)
        expect(event.tokens_out).to eq(24)
        expect(event.metadata["dedup_method"]).to eq("deterministic_prompt_id")
      end

      it "package survives when the turn had multiple assistant messages (message_ids.size > 1)" do
        pkg_event = package_turn(prompt_id: "prompt-abc", message_ids: [ "msg_1", "msg_2" ], user: user,
                                  tokens_in: 999, tokens_out: 111)
        event = otlp_api_request(prompt_id: "prompt-abc", user: user, tokens_in: 42, tokens_out: 24)

        described_class.new.perform(organization.id)

        expect(ToolEvent.where(id: event.id)).not_to exist
        pkg_event.reload
        expect(pkg_event.tokens_in).to eq(999)
        expect(pkg_event.tokens_out).to eq(111)
      end

      it "regression (bug B): two api_request siblings sharing one prompt_id+model — exactly one survives, none is orphaned" do
        pkg_event = package_turn(prompt_id: "prompt-abc", message_ids: [ "msg_1" ], user: user)
        sibling_1 = otlp_api_request(prompt_id: "prompt-abc", user: user, tokens_in: 42, tokens_out: 24)
        sibling_2 = otlp_api_request(prompt_id: "prompt-abc", user: user, tokens_in: 43, tokens_out: 25)

        described_class.new.perform(organization.id)

        expect(ToolEvent.where(id: pkg_event.id)).not_to exist
        survivors = ToolEvent.where(id: [ sibling_1.id, sibling_2.id ])
        expect(survivors.count).to eq(1)
      end

      it "regression (bug A): an api_error sibling (event_type 'other', per EVENT_TYPE_MAP) never wins survive_otlp! even sharing prompt_id+model with an api_request" do
        pkg_event = package_turn(prompt_id: "prompt-abc", message_ids: [ "msg_1" ], user: user, tokens_in: 999, tokens_out: 111)
        otlp_api_request(prompt_id: "prompt-abc", user: user, event_type: "other",
                          tokens_in: nil, tokens_out: nil, cost_usd: nil)
        request_event = otlp_api_request(prompt_id: "prompt-abc", user: user, tokens_in: 42, tokens_out: 24)

        described_class.new.perform(organization.id)

        expect(ToolEvent.where(id: pkg_event.id)).not_to exist
        expect(ToolEvent.find(request_event.id).tokens_in).to eq(42)
      end
    end

    context "below the confidence threshold" do
      it "stamps dedup_checked_at without merging, and does not destroy the event" do
        now = Time.current
        package_event(user: user, occurred_at: now)
        event = otlp_event(user: user, occurred_at: now + 55.seconds) # fuzzy confidence ~0.08, below default 0.7

        expect {
          described_class.new.perform(organization.id)
        }.not_to change(ToolEvent, :count)

        event.reload
        expect(event.metadata["dedup_checked_at"]).to be_present
        expect(event.metadata).not_to have_key("dedup_method")
      end
    end

    it "is idempotent — a second run does not re-process already-checked events" do
      now = Time.current
      package_event(user: user, occurred_at: now)
      otlp_event(user: user, occurred_at: now + 55.seconds)

      described_class.new.perform(organization.id)
      expect(ToolEvents::PackageOtlpDedupMatcher).not_to receive(:call)

      described_class.new.perform(organization.id)
    end

    it "respects the organization's min_attribution_confidence setting" do
      OrganizationSetting.set(organization, "min_attribution_confidence", 0.05)
      now = Time.current
      pkg_event = package_event(user: user, occurred_at: now)
      event = otlp_event(user: user, occurred_at: now + 55.seconds) # confidence ~0.08, above the lowered 0.05 threshold

      described_class.new.perform(organization.id)

      expect(ToolEvent.where(id: event.id)).not_to exist
      expect(pkg_event.reload.metadata["dedup_method"]).to eq("fuzzy")
    end

    it "never touches package-channel events (only walks the OTLP side)" do
      pkg_event = package_event(user: user, occurred_at: Time.current)

      expect {
        described_class.new.perform(organization.id)
      }.not_to change(ToolEvent, :count)

      expect(pkg_event.reload.metadata).not_to have_key("dedup_checked_at")
    end
  end
end
