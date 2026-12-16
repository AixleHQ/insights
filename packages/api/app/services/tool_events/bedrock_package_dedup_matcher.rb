# frozen_string_literal: true

module ToolEvents
  class BedrockPackageDedupMatcher
    WINDOW = 2.minutes

    Result = Struct.new(:matched_event, :confidence, :method, keyword_init: true)

    def self.call(bedrock_event)
      new(bedrock_event).call
    end

    def initialize(bedrock_event)
      @bedrock_event = bedrock_event
    end

    def call
      deterministic_match || fuzzy_match || no_match
    end

    private

    def no_match
      Result.new(matched_event: nil, confidence: 0.0, method: nil)
    end

    def deterministic_match
      message_id = @bedrock_event.metadata["message_id"]
      return nil if message_id.blank?

      candidates = candidate_scope
        .where("metadata -> 'message_ids' @> ?", [ message_id ].to_json)
        .to_a

      return nil if candidates.empty?

      if candidates.size > 1
        Rails.logger.warn(
          "[ToolEvents::BedrockPackageDedupMatcher] message_id #{message_id} matched " \
          "#{candidates.size} claude_code events for org #{@bedrock_event.organization_id} — " \
          "skipping as ambiguous rather than guessing"
        )
        return nil
      end

      Result.new(matched_event: candidates.first, confidence: 1.0, method: "deterministic_message_id")
    end

    def fuzzy_match
      return nil if @bedrock_event.user_id.blank?
      return nil if @bedrock_event.model.blank? || @bedrock_event.occurred_at.blank?

      candidates = candidate_scope
        .where(user_id: @bedrock_event.user_id, model: @bedrock_event.model)
        .where(occurred_at: (@bedrock_event.occurred_at - WINDOW)..(@bedrock_event.occurred_at + WINDOW))
        .to_a

      return nil unless candidates.size == 1

      Result.new(matched_event: candidates.first, confidence: confidence_for(candidates.first), method: "fuzzy")
    end

    def candidate_scope
      ToolEvent.for_organization(@bedrock_event.organization).by_tool("claude_code")
    end

    def confidence_for(candidate)
      delta = (candidate.occurred_at - @bedrock_event.occurred_at).abs
      [ 1.0 - (delta / WINDOW.to_f), 0.0 ].max
    end
  end
end
