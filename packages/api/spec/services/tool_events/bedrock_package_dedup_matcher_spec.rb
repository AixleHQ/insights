# frozen_string_literal: true

require "rails_helper"

RSpec.describe ToolEvents::BedrockPackageDedupMatcher do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  def bedrock_event(message_id: nil, user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current)
    create(:tool_event, :completion,
           organization: organization, user: user, tool_name: "bedrock_api",
           model: model, occurred_at: occurred_at,
           metadata: { "request_id" => SecureRandom.uuid, "message_id" => message_id }.compact)
  end

  def claude_code_event(message_ids: [], user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current)
    create(:tool_event,
           organization: organization, user: user, tool_name: "claude_code",
           model: model, occurred_at: occurred_at,
           metadata: { "session_id" => "sess:#{SecureRandom.uuid}", "message_ids" => message_ids })
  end

  describe ".call" do
    context "deterministic join (message_id)" do
      it "matches on a single shared message_id with full confidence" do
        claude_event = claude_code_event(message_ids: [ "msg_bdrk_abc" ])
        event = bedrock_event(message_id: "msg_bdrk_abc")

        result = described_class.call(event)

        expect(result.matched_event).to eq(claude_event)
        expect(result.confidence).to eq(1.0)
        expect(result.method).to eq("deterministic_message_id")
      end

      it "matches each of two bedrock events independently against the same multi-invocation turn" do
        claude_event = claude_code_event(message_ids: [ "msg_bdrk_first", "msg_bdrk_second" ])
        event_1 = bedrock_event(message_id: "msg_bdrk_first")
        event_2 = bedrock_event(message_id: "msg_bdrk_second")

        result_1 = described_class.call(event_1)
        result_2 = described_class.call(event_2)

        expect(result_1.matched_event).to eq(claude_event)
        expect(result_2.matched_event).to eq(claude_event)
        expect(result_1.method).to eq("deterministic_message_id")
        expect(result_2.method).to eq("deterministic_message_id")
      end

      it "does not match when the message_id isn't present in any claude_code event's message_ids" do
        claude_code_event(message_ids: [ "msg_bdrk_other" ])
        event = bedrock_event(message_id: "msg_bdrk_unmatched")

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
        expect(result.confidence).to eq(0.0)
      end

      it "skips as ambiguous (does not guess) when more than one claude_code event shares the message_id" do
        claude_code_event(message_ids: [ "msg_bdrk_dup" ])
        claude_code_event(message_ids: [ "msg_bdrk_dup" ])
        event = bedrock_event(message_id: "msg_bdrk_dup")

        expect(Rails.logger).to receive(:warn).with(/skipping as ambiguous/)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "does not cross organizations" do
        other_org = create(:organization)
        create(:tool_event, organization: other_org, tool_name: "claude_code",
                             metadata: { "session_id" => "sess:x", "message_ids" => [ "msg_bdrk_abc" ] })
        event = bedrock_event(message_id: "msg_bdrk_abc")

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end
    end

    context "fuzzy fallback (no message_id)" do
      it "matches the single same-user/model candidate inside the time window" do
        now = Time.current
        claude_event = claude_code_event(user: user, model: "claude-sonnet-4-6", occurred_at: now)
        event = bedrock_event(user: user, model: "claude-sonnet-4-6", occurred_at: now + 30.seconds)

        result = described_class.call(event)

        expect(result.matched_event).to eq(claude_event)
        expect(result.method).to eq("fuzzy")
        expect(result.confidence).to be_between(0.0, 1.0).exclusive
      end

      it "does not match when two candidates exist inside the window (ambiguous)" do
        now = Time.current
        claude_code_event(user: user, model: "claude-sonnet-4-6", occurred_at: now)
        claude_code_event(user: user, model: "claude-sonnet-4-6", occurred_at: now + 10.seconds)
        event = bedrock_event(user: user, model: "claude-sonnet-4-6", occurred_at: now + 20.seconds)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
        expect(result.confidence).to eq(0.0)
      end

      it "does not match when zero candidates exist inside the window" do
        event = bedrock_event(user: user, model: "claude-sonnet-4-6", occurred_at: Time.current)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
        expect(result.confidence).to eq(0.0)
      end

      it "excludes a candidate just outside the window boundary" do
        now = Time.current
        claude_code_event(user: user, model: "claude-sonnet-4-6", occurred_at: now - described_class::WINDOW - 1.second)
        event = bedrock_event(user: user, model: "claude-sonnet-4-6", occurred_at: now)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "is skipped entirely (never attempted) when the bedrock event has no user_id" do
        claude_code_event(user: user, model: "claude-sonnet-4-6", occurred_at: Time.current)
        event = bedrock_event(user: nil, model: "claude-sonnet-4-6", occurred_at: Time.current)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end

      it "does not match a different model even with the same user and timestamp" do
        claude_code_event(user: user, model: "claude-opus-4-8", occurred_at: Time.current)
        event = bedrock_event(user: user, model: "claude-sonnet-4-6", occurred_at: Time.current)

        result = described_class.call(event)

        expect(result.matched_event).to be_nil
      end
    end
  end
end
