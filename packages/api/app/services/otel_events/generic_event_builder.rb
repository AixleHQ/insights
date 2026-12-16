# frozen_string_literal: true

module OtelEvents
  class GenericEventBuilder < EventBuilder
    REJECTED_ATTRIBUTE_KEYS = (
      ClaudeCodeEventBuilder::REJECTED_ATTRIBUTE_KEYS +
      CursorEventBuilder::REJECTED_ATTRIBUTE_KEYS +
      CodexEventBuilder::REJECTED_ATTRIBUTE_KEYS +
      GeminiCliEventBuilder::REJECTED_ATTRIBUTE_KEYS
    ).uniq.freeze

    REJECTED_ATTRIBUTE_KEY_PREFIXES = ClaudeCodeEventBuilder::REJECTED_ATTRIBUTE_KEY_PREFIXES

    REJECTED_KEY_PATTERN = /(\A|[._])(email|command|cmd|path|cwd|secret|password|credential|api_key|apikey)\z/

    UNRECOGNISED_TOOL_NAME = "custom"

    # GenAI semantic conventions (FLOW-358): the response model is the one that answered,
    # so it wins over the requested one; older attribute names are still accepted.
    MODEL_ATTRIBUTE_KEYS = %w[gen_ai.response.model gen_ai.request.model].freeze
    TOKENS_IN_ATTRIBUTE_KEYS = %w[gen_ai.usage.input_tokens gen_ai.usage.prompt_tokens input_tokens].freeze
    TOKENS_OUT_ATTRIBUTE_KEYS = %w[gen_ai.usage.output_tokens gen_ai.usage.completion_tokens output_tokens].freeze
    GEN_AI_INPUT_TOKENS_KEY = "gen_ai.usage.input_tokens"
    CACHE_READ_ATTRIBUTE_KEYS = %w[gen_ai.usage.cache_read.input_tokens].freeze
    CACHE_WRITE_ATTRIBUTE_KEYS = %w[gen_ai.usage.cache_write.input_tokens gen_ai.usage.cache_creation.input_tokens].freeze

    private

    def rejected_attribute?(key)
      super || key.to_s.match?(REJECTED_KEY_PATTERN)
    end

    def build_event_params(record, attrs, organization, user, project_id, repository_id)
      {
        organization_id: organization.id,
        user_id: user&.id,
        tool_name: UNRECOGNISED_TOOL_NAME,
        project_id: project_id,
        repository_id: repository_id,
        ingest_channel: "otlp",
        event_type: "other",
        model: first_present(attrs, MODEL_ATTRIBUTE_KEYS),
        tokens_in: tokens_in_for(attrs),
        tokens_out: first_present(attrs, TOKENS_OUT_ATTRIBUTE_KEYS)&.to_i,
        cache_read_tokens: cache_read_for(attrs),
        cache_write_tokens: cache_write_for(attrs),
        occurred_at: otel_timestamp(record["timeUnixNano"]).iso8601,
        metadata: unrecognised_metadata(attrs)
      }.compact
    end

    def unrecognised_metadata(attrs)
      attrs.merge(
        "otel_event_name" => attrs["event.name"],
        "otel_service_name" => resource_attributes["service.name"],
        "otel_unrecognised" => true
      ).compact
    end

    def cache_read_for(attrs)
      first_present(attrs, CACHE_READ_ATTRIBUTE_KEYS)&.to_i
    end

    def cache_write_for(attrs)
      first_present(attrs, CACHE_WRITE_ATTRIBUTE_KEYS)&.to_i
    end

    # Semconv input tokens include both cache reads and cache writes; both are priced on
    # their own columns, so both are subtracted (FLOW-358: subtracting only the reads
    # priced cache writes twice).
    def tokens_in_for(attrs)
      semconv = attrs[GEN_AI_INPUT_TOKENS_KEY]
      return first_present(attrs, TOKENS_IN_ATTRIBUTE_KEYS)&.to_i if semconv.nil?

      [ semconv.to_i - cache_read_for(attrs).to_i - cache_write_for(attrs).to_i, 0 ].max
    end

    def first_present(attrs, keys)
      keys.filter_map { |key| attrs[key] }.first
    end
  end
end
