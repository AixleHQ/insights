# frozen_string_literal: true

require "rails_helper"

RSpec.describe BedrockDedupJob do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  def bedrock_event(message_id: nil, user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current,
                     tokens_in: 42, tokens_out: 24, cost_usd: 0.005, organization: self.organization)
    create(:tool_event, :completion,
           organization: organization, user: user, tool_name: "bedrock_api",
           model: model, occurred_at: occurred_at, tokens_in: tokens_in, tokens_out: tokens_out, cost_usd: cost_usd,
           metadata: {
             "request_id" => SecureRandom.uuid, "message_id" => message_id,
             "identity_arn" => "arn:aws:sts::123456789012:assumed-role/<AWS_PROFILE>/#{user&.email}",
             "email" => user&.email, "inference_profile_arn" => "arn:aws:bedrock:us-east-1:123456789012:application-inference-profile/abc"
           }.compact)
  end

  def claude_code_event(message_ids: [], user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current,
                         tokens_in: 999, tokens_out: 111, organization: self.organization)
    create(:tool_event,
           organization: organization, user: user, tool_name: "claude_code",
           model: model, occurred_at: occurred_at, tokens_in: tokens_in, tokens_out: tokens_out,
           metadata: { "session_id" => "sess:#{SecureRandom.uuid}", "message_ids" => message_ids })
  end

  describe "#perform" do
    it "processes multiple organizations and rescues a per-org error without aborting the run" do
      other_org = create(:organization)
      claude_code_event(organization: organization)
      allow(ToolEvent).to receive(:for_organization).and_call_original
      allow(ToolEvent).to receive(:for_organization).with(organization).and_raise(StandardError, "boom")

      stats = described_class.new.perform(nil)

      expect(stats[:organizations_processed]).to be >= 1
      expect(stats[:errors]).to include(hash_including(organization_id: organization.id, error: "boom"))
      expect(Organization.where(id: other_org.id)).to exist
    end

    context "1:1 deterministic match" do
      it "merges log-side fields onto the package event and destroys the bedrock_api row" do
        claude_event = claude_code_event(message_ids: [ "msg_bdrk_abc" ], user: user, tokens_in: 999, tokens_out: 111)
        event = bedrock_event(message_id: "msg_bdrk_abc", user: user, model: "claude-opus-4-8", tokens_in: 42, tokens_out: 24, cost_usd: 0.005)

        expect {
          described_class.new.perform(organization.id)
        }.to change(ToolEvent, :count).by(-1)

        expect(ToolEvent.where(id: event.id)).not_to exist
        claude_event.reload
        expect(claude_event.model).to eq("claude-opus-4-8")
        expect(claude_event.tokens_in).to eq(42)
        expect(claude_event.tokens_out).to eq(24)
        expect(claude_event.cost_usd.to_f).to eq(0.005)
        expect(claude_event.metadata["dedup_method"]).to eq("deterministic_message_id")
        expect(claude_event.metadata["dedup_confidence"]).to eq(1.0)
        expect(claude_event.metadata["email"]).to eq(user.email)
        expect(claude_event.metadata["inference_profile_arn"]).to be_present
      end
    end

    context "1:N deterministic match (a turn with a tool-use round-trip)" do
      it "destroys both matched bedrock_api rows without overwriting the already-summed tokens/cost" do
        claude_event = claude_code_event(message_ids: [ "msg_bdrk_first", "msg_bdrk_second" ], user: user, tokens_in: 999, tokens_out: 111)
        event_1 = bedrock_event(message_id: "msg_bdrk_first", user: user, tokens_in: 10, tokens_out: 5)
        event_2 = bedrock_event(message_id: "msg_bdrk_second", user: user, tokens_in: 20, tokens_out: 8)

        described_class.new.perform(organization.id)

        expect(ToolEvent.where(id: [ event_1.id, event_2.id ])).not_to exist
        claude_event.reload
        expect(claude_event.tokens_in).to eq(999)
        expect(claude_event.tokens_out).to eq(111)
        expect(claude_event.metadata["dedup_method"]).to eq("deterministic_message_id")
      end
    end

    context "below the confidence threshold" do
      it "stamps dedup_checked_at without merging, and does not destroy the event" do
        now = Time.current
        claude_code_event(user: user, occurred_at: now)
        event = bedrock_event(user: user, occurred_at: now + 100.seconds) # fuzzy confidence ~0.17, below default 0.7

        expect {
          described_class.new.perform(organization.id)
        }.not_to change(ToolEvent, :count)

        event.reload
        expect(event.metadata["dedup_checked_at"]).to be_present
        expect(event.metadata).not_to have_key("dedup_method")
      end
    end

    context "user_id not yet resolved (AttributionJob hasn't caught up)" do
      it "does not stamp dedup_checked_at, leaving the event eligible for a later run" do
        now = Time.current
        claude_code_event(user: user, occurred_at: now)
        event = bedrock_event(occurred_at: now + 1.second) # no user — AttributionJob hasn't run yet

        expect {
          described_class.new.perform(organization.id)
        }.not_to change(ToolEvent, :count)

        event.reload
        expect(event.metadata["dedup_checked_at"]).to be_nil
      end

      it "still matches deterministically without needing user_id" do
        claude_event = claude_code_event(message_ids: [ "msg_bdrk_abc" ], user: user)
        event = bedrock_event(message_id: "msg_bdrk_abc") # no user on the bedrock side

        expect {
          described_class.new.perform(organization.id)
        }.to change(ToolEvent, :count).by(-1)

        expect(ToolEvent.where(id: event.id)).not_to exist
        expect(claude_event.reload.metadata["dedup_method"]).to eq("deterministic_message_id")
      end
    end

    it "is idempotent — a second run does not re-process already-checked events" do
      now = Time.current
      claude_code_event(user: user, occurred_at: now)
      bedrock_event(user: user, occurred_at: now + 100.seconds)

      described_class.new.perform(organization.id)
      expect(ToolEvents::BedrockPackageDedupMatcher).not_to receive(:call)

      described_class.new.perform(organization.id)
    end

    it "respects the organization's min_attribution_confidence setting" do
      OrganizationSetting.set(organization, "min_attribution_confidence", 0.1)
      now = Time.current
      claude_event = claude_code_event(user: user, occurred_at: now)
      event = bedrock_event(user: user, occurred_at: now + 100.seconds) # confidence ~0.17, above the lowered 0.1 threshold

      described_class.new.perform(organization.id)

      expect(ToolEvent.where(id: event.id)).not_to exist
      expect(claude_event.reload.metadata["dedup_method"]).to eq("fuzzy")
    end
  end
end
