# frozen_string_literal: true

module ToolEvents
  class PackageOtlpDedupMatcher
    WINDOW = 1.minute

    Result = Struct.new(:matched_event, :confidence, :method, keyword_init: true)

    def self.call(otlp_event)
      new(otlp_event).call
    end

    def initialize(otlp_event)
      @otlp_event = otlp_event
    end

    def call
      deterministic_match || prompt_id_match || fuzzy_match || no_match
    end

    private

    def no_match
      Result.new(matched_event: nil, confidence: 0.0, method: nil)
    end

    def deterministic_match
      request_id = @otlp_event.metadata["request_id"]
      return nil if request_id.blank?

      candidates = candidate_scope
        .where("metadata -> 'request_ids' @> ?", [ request_id ].to_json)
        .to_a

      return nil if candidates.empty?

      if candidates.size > 1
        Rails.logger.warn(
          "[ToolEvents::PackageOtlpDedupMatcher] request_id #{request_id} matched " \
          "#{candidates.size} package claude_code events for org #{@otlp_event.organization_id} — " \
          "skipping as ambiguous rather than guessing"
        )
        return nil
      end

      Result.new(matched_event: candidates.first, confidence: 1.0, method: "deterministic_request_id")
    end

    def prompt_id_match
      return nil unless @otlp_event.event_type == "api_request"

      prompt_id = @otlp_event.prompt_id
      return nil if prompt_id.blank? || @otlp_event.model.blank?

      candidates = candidate_scope
        .with_prompt_id(prompt_id)
        .where(model: @otlp_event.model)
        .to_a

      return nil if candidates.empty?

      if candidates.size > 1
        Rails.logger.warn(
          "[ToolEvents::PackageOtlpDedupMatcher] prompt_id #{prompt_id} matched " \
          "#{candidates.size} package claude_code events for org #{@otlp_event.organization_id} — " \
          "skipping as ambiguous rather than guessing"
        )
        return nil
      end

      Result.new(matched_event: candidates.first, confidence: 1.0, method: "deterministic_prompt_id")
    end

    def fuzzy_match
      return nil if @otlp_event.user_id.blank?
      return nil if @otlp_event.model.blank? || @otlp_event.occurred_at.blank?

      candidates = candidate_scope
        .where(user_id: @otlp_event.user_id, model: @otlp_event.model)
        .where(occurred_at: (@otlp_event.occurred_at - WINDOW)..(@otlp_event.occurred_at + WINDOW))
        .to_a

      return nil unless candidates.size == 1

      Result.new(matched_event: candidates.first, confidence: confidence_for(candidates.first), method: "fuzzy")
    end

    def candidate_scope
      ToolEvent.for_organization(@otlp_event.organization)
               .by_tool("claude_code")
               .not_ingested_via_otlp
    end

    def confidence_for(candidate)
      delta = (candidate.occurred_at - @otlp_event.occurred_at).abs
      [ 1.0 - (delta / WINDOW.to_f), 0.0 ].max
    end
  end
end
