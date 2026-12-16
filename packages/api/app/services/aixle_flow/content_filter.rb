# frozen_string_literal: true

module AixleFlow
  # Keeps conversation content out of everything Insights stores from Flow's raw agent
  # OTLP: tool_events metadata and the raw chunk kept in RawEventStore.
  #
  # Flow forwards the agents' full telemetry (prompts, replies, tool arguments and
  # output, Claude Code's raw API bodies). Insights stores none of it. The OTel event
  # builders already drop their own REJECTED_ATTRIBUTE_KEYS; this filter is the second
  # line, and also catches keys no builder knows yet:
  #
  # - known content and identity keys of every runtime, and their prefixes;
  # - any key matching GenericEventBuilder::REJECTED_KEY_PATTERN (email, command, path, …)
  #   or CONTENT_KEY_PATTERN (a key that ends in text, prompt, response, message, args, …);
  # - keys Insights reads as attribution or risk hints (ATTRIBUTION_HINT_KEYS): only Flow's
  #   resource identity attributes a Flow row;
  # - any string longer than MAX_VALUE_LENGTH. Ids, model and tool names, flags and
  #   counts are short; free text is not. A long value is dropped, never truncated, so
  #   no fragment of a prompt survives.
  # - any non-scalar value (OTLP kvlist / array): nested content;
  # - any string Postgres cannot store (NUL, invalid UTF-8), so one odd value never fails
  #   the whole chunk.
  module ContentFilter
    module_function

    MAX_VALUE_LENGTH = 256
    MAX_KEYS = 100

    BUILDER_REJECTED_KEYS = [
      OtelEvents::ClaudeCodeEventBuilder, OtelEvents::CodexEventBuilder,
      OtelEvents::GeminiCliEventBuilder, OtelEvents::KiroEventBuilder,
      OtelEvents::CursorEventBuilder, OtelEvents::GrokEventBuilder, OtelEvents::GenericEventBuilder
    ].flat_map { |builder| builder::REJECTED_ATTRIBUTE_KEYS }

    CONTENT_KEYS = (BUILDER_REJECTED_KEYS + OtelEvents::EventBuilder::PROMPT_TEXT_KEYS + %w[
      prompt response completion content contents message messages text
      body request_body response_body raw_body
      arguments function_args output reasoning thinking
      tool_input tool_output tool_response tool_result tool_parameters tool_args
      error error_message agent_message
      system_prompt system_instructions instructions
      request_text response_text
      user.email email
    ] + [ "error.message" ]).uniq.freeze # safe-error: an OTLP attribute key dropped as content, never exception text

    # A key ending in one of these words carries free text, whatever the runtime.
    CONTENT_KEY_PATTERN = /(\A|[._])(text|prompt|prompts|response|completion|content|contents|body|message|messages|
      arguments|args|output|input|reasoning|thinking|instructions|command_line|query)\z/x

    # Metadata keys other parts of Insights read as attribution or risk signals
    # (OtelEvents::EventBuilder::ATTRIBUTION_RESOURCE_KEYS, Ai::CorrelationService,
    # UsageAdapter#actor_hint_case, RiskAlertsQuery). A Flow row is attributed by Flow's
    # resource only and is never risk-scanned, so an agent cannot set these.
    ATTRIBUTION_HINT_KEYS = (OtelEvents::EventBuilder::ATTRIBUTION_RESOURCE_KEYS + %w[
      external_user_id machine_id ip_address git_author_email identity_arn risk_level
    ]).freeze

    # Resource attributes kept in the raw copy of a chunk: Flow's identity and the
    # agent's name/version. Everything else on the resource is the agent's and filtered.
    RAW_RESOURCE_KEYS = %w[
      service.name service.version user.email insights.project.id vcs.repository.url.full
    ].freeze

    CONTENT_KEY_PREFIXES = %w[
      tool_input. tool_parameters. tool_output. tool_response.
      gen_ai.prompt gen_ai.completion gen_ai.input. gen_ai.output. gen_ai.system_instructions
      gen_ai.tool.call.arguments gen_ai.tool.call.result
      http.request.body http.response.body
    ].freeze

    def keep?(key, value)
      return false unless key.is_a?(String)
      return false if content_key?(key)

      scalar_kept?(value)
    end

    def content_key?(key)
      CONTENT_KEYS.include?(key) || ATTRIBUTION_HINT_KEYS.include?(key) ||
        key.start_with?(*CONTENT_KEY_PREFIXES) ||
        key.match?(CONTENT_KEY_PATTERN) ||
        key.match?(OtelEvents::GenericEventBuilder::REJECTED_KEY_PATTERN)
    end

    def scalar_kept?(value)
      case value
      when String then value.length <= MAX_VALUE_LENGTH && storable_string?(value)
      when Float then value.finite?
      when Integer, true, false, nil then true
      else false
      end
    end

    # Postgres refuses NUL in text and jsonb; invalid UTF-8 cannot be serialized.
    def storable_string?(value)
      value.valid_encoding? && !value.include?("\u0000")
    end

    # A flat Hash with content removed and at most MAX_KEYS entries.
    def filter_hash(hash)
      hash.select { |key, value| keep?(key, value) }.first(MAX_KEYS).to_h
    end

    # An OTLP attribute list ([{ "key" => k, "value" => AnyValue }]) with content removed.
    def filter_attribute_list(list)
      return list unless list.is_a?(Array)

      list.select do |entry|
        entry.is_a?(Hash) && keep?(entry["key"], OtlpAttributes.unwrap(entry["value"])) &&
          !nested_value?(entry["value"])
      end
    end

    def nested_value?(value)
      value.is_a?(Hash) && (value.key?("kvlistValue") || value.key?("arrayValue") || value.key?("bytesValue"))
    end

    # A copy of an OTLP ResourceLogs request with content removed: record and scope
    # attributes filtered, record `body` dropped, resource attributes reduced to Flow's
    # (`aixle_flow.*`) and RAW_RESOURCE_KEYS. The agent's own resource attributes can carry
    # a prompt (process.command_args of `claude -p "…"`).
    def scrub_logs_request(json)
      return json unless json.is_a?(Hash) && json["resourceLogs"].is_a?(Array)

      json.merge("resourceLogs" => json["resourceLogs"].map { |resource_log| scrub_resource_log(resource_log) })
    end

    def scrub_resource_log(resource_log)
      return resource_log unless resource_log.is_a?(Hash) && resource_log["scopeLogs"].is_a?(Array)

      scopes = resource_log["scopeLogs"].map do |scope|
        next scope unless scope.is_a?(Hash) && scope["logRecords"].is_a?(Array)

        scope.merge("logRecords" => scope["logRecords"].map { |record| scrub_record(record) })
             .then { |s| s["scope"].is_a?(Hash) ? s.merge("scope" => scrub_scope(s["scope"])) : s }
      end
      resource_log.merge("scopeLogs" => scopes).then { |r| scrub_resource(r) }
    end

    def scrub_scope(scope)
      scope.merge("attributes" => filter_attribute_list(scope["attributes"]))
    end

    def scrub_resource(resource_log)
      resource = resource_log["resource"]
      return resource_log unless resource.is_a?(Hash) && resource["attributes"].is_a?(Array)

      kept = resource["attributes"].select do |entry|
        entry.is_a?(Hash) && entry["key"].is_a?(String) &&
          (entry["key"].start_with?("aixle_flow.") || RAW_RESOURCE_KEYS.include?(entry["key"])) &&
          !nested_value?(entry["value"]) && scalar_kept?(OtlpAttributes.unwrap(entry["value"]))
      end
      resource_log.merge("resource" => resource.merge("attributes" => kept))
    end

    def scrub_record(record)
      return record unless record.is_a?(Hash)

      record.except("body").merge("attributes" => filter_attribute_list(record["attributes"]))
    end

    # A copy of an OTLP ResourceSpans request with content removed (FLOW-358): span, event
    # and scope attributes filtered like log records (gen_ai.input/output messages, system
    # instructions, tool arguments and results, any long or nested value go), links dropped,
    # resource reduced as for logs. Ids, names, kinds, times, status and usage counts stay.
    def scrub_traces_request(json)
      return json unless json.is_a?(Hash) && json["resourceSpans"].is_a?(Array)

      json.merge("resourceSpans" => json["resourceSpans"].map { |resource_spans| scrub_resource_spans(resource_spans) })
    end

    def scrub_resource_spans(resource_spans)
      return resource_spans unless resource_spans.is_a?(Hash) && resource_spans["scopeSpans"].is_a?(Array)

      scopes = resource_spans["scopeSpans"].map do |scope|
        next scope unless scope.is_a?(Hash) && scope["spans"].is_a?(Array)

        scope.merge("spans" => scope["spans"].map { |span| scrub_span(span) })
             .then { |s| s["scope"].is_a?(Hash) ? s.merge("scope" => scrub_scope(s["scope"])) : s }
      end
      resource_spans.merge("scopeSpans" => scopes).then { |r| scrub_resource(r) }
    end

    def scrub_span(span)
      return span unless span.is_a?(Hash)

      events = Array(span["events"]).filter_map do |event|
        next unless event.is_a?(Hash)

        event.slice("timeUnixNano", "name").merge("attributes" => filter_attribute_list(event["attributes"]))
      end
      status = span["status"].is_a?(Hash) ? span["status"].slice("code") : span["status"]
      span.except("links", "events", "status")
          .merge("attributes" => filter_attribute_list(span["attributes"]), "events" => events)
          .then { |s| status.nil? ? s : s.merge("status" => status) }
    end
  end
end
