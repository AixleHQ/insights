# frozen_string_literal: true

module AixleFlow
  # Maps one of the agents' OWN OTLP log records, relayed by Flow (FLOW-fix), to a
  # tool_events row for ToolEvents::BatchConnectorUpsert. Pure: no database writes.
  #
  # Parsing is the OTel path's: OtelEvents::EventBuilder picks the runtime's builder
  # from the agent's own service.name (Flow moves it to aixle_flow.agent.service.name)
  # or the record's event name. Identity is Flow's: attribution comes from the
  # resource (AixleFlow::Attribution), never from the record (Claude Code's record
  # user.email is the credential's account, which in Flow can be a shared login).
  #
  #   Invalid  – the record is refused (partialSuccess), with a fixed literal reason.
  #   Skipped  – not stored, not refused. `reason` says why: a runtime or format Insights
  #              does not parse yet (UNREADABLE_REASONS, counted on the connection so the
  #              owner sees it, FLOW-358) or a record that is noise by design (no_usage).
  #              An unknown format keeps arbitrary attributes, i.e. content.
  class RawRecordMapper
    class Invalid < StandardError; end

    class Skipped < StandardError
      attr_reader :reason

      def initialize(reason)
        @reason = reason
        super(reason)
      end
    end

    # Skips the owner should see: Insights cannot read these records yet.
    UNREADABLE_REASONS = %w[unsupported_runtime unsupported_format].freeze

    DEDUP_KEY = "aixle_flow.record.id"
    INGEST_FORMAT = "raw_otlp"
    MAX_RECORD_ID = 256
    MAX_INT = RecordMapper::MAX_INT
    MAX_COST = RecordMapper::MAX_COST

    # Flow's runtime id -> the service.name the OTel builders recognise, used when Flow
    # did not pass the agent's own service.name.
    AGENT_SERVICE_NAMES = {
      "claude_code" => "claude-code",
      "codex" => "codex",
      "gemini_cli" => "gemini-cli",
      "kiro_cli" => "kiro",
      "cursor_cli" => "cursor",
      "grok" => "grok-cli",
      "antigravity_cli" => "antigravity-cli"
    }.freeze

    # The only builder a runtime's records may be parsed with. A runtime that is not
    # here (copilot_cli, grok, antigravity_cli, an unknown one) is skipped, and so is a
    # record that lands on another builder: detection by event name or provider would
    # otherwise parse a GenAI semconv record of an unsupported runtime as Gemini CLI's.
    # A row without these values carries no usage.
    USAGE_COLUMNS = %i[tokens_in tokens_out cost_usd].freeze

    AGENT_BUILDERS = {
      "claude_code" => "OtelEvents::ClaudeCodeEventBuilder",
      "codex" => "OtelEvents::CodexEventBuilder",
      "gemini_cli" => "OtelEvents::GeminiCliEventBuilder",
      # Kiro's own OTLP records, or its hook records relayed by Flow (task 10).
      "kiro_cli" => %w[OtelEvents::KiroEventBuilder OtelEvents::KiroHookEventBuilder],
      "cursor_cli" => "OtelEvents::CursorEventBuilder",
      "grok" => "OtelEvents::GrokEventBuilder",
      "antigravity_cli" => "OtelEvents::AntigravityEventBuilder"
    }.freeze

    # Runtimes whose usage on Flow's relay is counted from another record of the same call
    # (FLOW-358): Grok's from Flow's proxy record of the xAI reply. Their own records are
    # activity: usage and cost are stripped, and their api_request is not a row of its own.
    ACTIVITY_ONLY_AGENTS = %w[grok].freeze
    USAGE_PARAM_KEYS = %i[tokens_in tokens_out cache_read_tokens cache_write_tokens cost_usd base_input_tokens].freeze

    # Every row has exactly these keys: BatchConnectorUpsert builds its INSERT column
    # list from the first row, so rows of one batch must not differ in keys.
    ROW_KEYS = %i[
      unique_value organization_id user_id project_id repository_id tool_name event_type
      model tokens_in tokens_out tokens_total cache_read_tokens cache_write_tokens
      cost_usd cost_source duration_ms prompt_id occurred_at metadata
    ].freeze

    PROMPT_ID_KEYS = %w[prompt.id prompt_id aixle.prompt.id].freeze

    # The OTel builders' resource attributes: the chunk's, with the agent's own
    # service.name restored.
    def self.parser_resource(resource_attributes)
      agent_service = resource_attributes["aixle_flow.agent.service.name"]
      service = agent_service.presence || AGENT_SERVICE_NAMES[resource_attributes["aixle_flow.agent.type"].to_s]
      resource_attributes.merge("service.name" => service)
    end

    def self.call(**kwargs)
      new(**kwargs).call
    end

    # [[row, scan_payload], …]: scan_payload is nil unless the row carries prompt or reply
    # text. One pair per record, plus the rows a session record adds (an Antigravity
    # transcript line's reply, FLOW-358 task 09).
    def self.map(**kwargs)
      mapper = new(**kwargs)
      row = mapper.call
      [ [ row, mapper.scan_payload ], *mapper.extra_rows ]
    end

    # Further [row, scan_payload] pairs of the same record; none by default.
    def extra_rows
      @extra_rows || []
    end

    # Prompt / reply text of the record for AixleFlow::ContentScan (risk classification and
    # prompt capture, FLOW-fix), in the shape the /otel path stores in RawEventStore: the
    # builder's scrubbed record with its attributes as `metadata` (the builder renamed
    # `prompt` / `response` to prompt_text / assistant_text and dropped its rejected keys).
    # nil when the record has no text. The text never goes to tool_events.metadata.
    attr_reader :scan_payload

    # attribution: AixleFlow::Attribution's hash; user: the User it resolved, or nil.
    # pricing_organization: the organization when it has pricing overrides, else nil, so
    # pricing does not query the overrides once per row (LogsIngest checks once per chunk).
    def initialize(record:, resource_attributes:, parser_resource:, attribution:, user:, connector:,
                   pricing_organization: connector.organization, now: Time.current)
      @record = record
      @resource = resource_attributes
      @parser_resource = parser_resource
      @attribution = attribution
      @user = user
      @connector = connector
      @pricing_organization = pricing_organization
      @now = now
    end

    def call
      raise Invalid, "record is not an object" unless @record.is_a?(Hash)

      @attrs = OtlpAttributes.to_h(@record["attributes"])
      record_id = self.class.record_id(@attrs) || raise(Invalid, "#{DEDUP_KEY} missing")
      parsed = parse
      row = build_row(record_id, activity_only(parsed[:event_params]))
      # Events the runtime itself leaves untyped and that carry no usage (Claude Code's raw
      # API body records, auth and internal events, …) are noise at Flow's volume: skipped.
      raise Skipped, "no_usage" if row[:event_type] == "other" && USAGE_COLUMNS.all? { |column| row[column].nil? }

      @scan_payload = build_scan_payload(parsed)
      split_reply(record_id, row, parsed[:event_params])
      row
    end

    def self.record_id(attrs)
      id = attrs[DEDUP_KEY]
      return nil unless id.is_a?(String) && ContentFilter.storable_string?(id)

      id = id.strip
      id if id.present? && id.length <= MAX_RECORD_ID
    end

    private

    def agent_type
      @resource["aixle_flow.agent.type"]
    end

    # ACTIVITY_ONLY_AGENTS: no usage or cost from this record, and its api_request becomes
    # `other` (skipped: the call's row comes from the record that carries its usage).
    # A usage record that also carries the reply (Gemini CLI's api_response with
    # response_text, FLOW-358 task 10) gives the reply its own assistant_response row
    # (`<record id>:response`, no usage), as every other runtime does, and the scan goes
    # with it.
    def split_reply(record_id, row, params)
      metadata = @scan_payload&.dig("metadata")
      return unless row[:event_type] == "api_request" && metadata&.key?("assistant_text")

      reply_params = params.except(*USAGE_PARAM_KEYS).merge(event_type: "assistant_response")
      reply_row = build_row("#{record_id}:response", reply_params)
      prompt_only = metadata.except("assistant_text")
      reply_scan = @scan_payload.merge("metadata" => metadata.except("prompt_text"))
      @scan_payload = prompt_only.key?("prompt_text") ? @scan_payload.merge("metadata" => prompt_only) : nil
      @extra_rows = [ [ reply_row, reply_scan ] ]
    end

        def activity_only(params)
      return params unless ACTIVITY_ONLY_AGENTS.include?(agent_type.to_s)

      params = params.except(*USAGE_PARAM_KEYS)
      params[:event_type] == "api_request" ? params.merge(event_type: "other") : params
    end

    def parse
      expected = AGENT_BUILDERS[agent_type.to_s]
      raise Skipped, "unsupported_runtime" if expected.nil?

      builder = OtelEvents::EventBuilder.for(record: @record, resource_attributes: @parser_resource)
      raise Skipped, "unsupported_format" unless Array(expected).include?(builder.class.name)

      builder.call(@record, organization: @connector.organization, user: @user,
                            project_id: @attribution[:project_id],
                            repository_id: @attribution[:repository_id])
    rescue Skipped, TransientError
      # An unavailable database, Redis or network is not the record's fault: it propagates
      # so the chunk is answered 5xx and Flow re-sends it, instead of refusing the record
      # for good in partialSuccess.
      raise
    rescue StandardError => e
      # A builder failure refuses this record only; the rest of the chunk is kept.
      Rails.error.report(e, context: { component: "aixle_flow", stage: "raw_record_parse",
                                       connector_id: @connector.id }, handled: true)
      raise Invalid, "record could not be parsed"
    end

    def build_row(record_id, params) # rubocop:disable Metrics/MethodLength
      tool = RecordMapper.tool_name_for(agent_type)
      model = storable(ModelStringNormalizer.normalize(params[:model]))
      tokens = usage_tokens(params)
      cost, cost_source = resolve_cost(params[:cost_usd], model:, tokens:, tool:)
      builder_metadata = params[:metadata].is_a?(Hash) ? params[:metadata].stringify_keys : {}

      row = {
        unique_value: record_id,
        organization_id: @connector.organization_id,
        user_id: @attribution[:user_id],
        project_id: @attribution[:project_id],
        repository_id: @attribution[:repository_id],
        tool_name: tool,
        event_type: event_type(params[:event_type]),
        model: model,
        tokens_in: tokens[:input],
        tokens_out: tokens[:output],
        tokens_total: total_tokens(tokens),
        cache_read_tokens: tokens[:cache_read],
        cache_write_tokens: tokens[:cache_write],
        cost_usd: cost,
        cost_source: cost_source,
        duration_ms: bounded_integer(params[:duration_ms]),
        prompt_id: prompt_id(builder_metadata),
        occurred_at: occurred_at(params[:occurred_at]),
        metadata: build_metadata(builder_metadata, record_id:, tool:, cost:, cost_source:)
      }
      row.slice(*ROW_KEYS)
    end

    SCAN_TEXT_KEYS = OtelEvents::EventBuilder::PROMPT_TEXT_KEYS

    def build_scan_payload(parsed)
      attrs = parsed[:attrs].is_a?(Hash) ? parsed[:attrs] : {}
      return nil if SCAN_TEXT_KEYS.none? { |key| attrs[key].is_a?(String) && attrs[key].strip.present? }

      record = parsed[:raw_record].is_a?(Hash) ? parsed[:raw_record] : {}
      metadata = attrs.except(*ContentFilter::ATTRIBUTION_HINT_KEYS)
      metadata["prompt_text"] = PromptText.clean(metadata["prompt_text"]) if metadata.key?("prompt_text")
      record.except("body").merge("metadata" => metadata)
    end

    def event_type(value)
      ToolEvent::EVENT_TYPES.include?(value.to_s) ? value.to_s : "other"
    end

    # Null stays null (PRD US 16): a missing count is unknown, never zero.
    def usage_tokens(params)
      tokens = {
        input: token_count(params[:tokens_in], "tokens_in"),
        output: token_count(params[:tokens_out], "tokens_out"),
        cache_read: token_count(params[:cache_read_tokens], "cache_read_tokens"),
        cache_write: token_count(params[:cache_write_tokens], "cache_write_tokens")
      }
      # Parity with ToolEvents::Upsert#normalize_cache_inflated_tokens!: a builder that
      # reports the uncached base (Codex, Gemini CLI) wins over an inflated input count.
      base = token_count(params[:base_input_tokens], "base_input_tokens")
      tokens[:input] = base if base && tokens[:input] && tokens[:input] > base
      tokens
    end

    def token_count(value, name)
      return nil if value.nil?

      number = Integer(value, exception: false) || Float(value, exception: false)&.to_i
      raise Invalid, "#{name} is not a number" if number.nil?
      raise Invalid, "#{name} is out of range" if number.negative? || number > MAX_INT

      number
    end

    def bounded_integer(value)
      number = value.nil? ? nil : Integer(value, exception: false)
      number if number && number >= 0 && number <= MAX_INT
    end

    def total_tokens(tokens)
      return nil if tokens[:input].nil? && tokens[:output].nil?

      total = tokens[:input].to_i + tokens[:output].to_i
      raise Invalid, "tokens_total is out of range" if total > MAX_INT

      total
    end

    # nil for a string Postgres cannot store (NUL, invalid UTF-8).
    def storable(value)
      return value unless value.is_a?(String)

      ContentFilter.storable_string?(value) ? value : nil
    end

    # Parity with ToolEvents::Upsert#enrich_cost!: a reported cost is kept (client);
    # with tokens but no reported cost, the row is priced (server_estimated).
    def resolve_cost(reported, model:, tokens:, tool:)
      reported = reported_cost(reported)
      return [ reported, "client" ] if reported&.positive?

      if model.present? && model != ModelStringNormalizer::UNKNOWN && (tokens[:input] || tokens[:output])
        return [ price(model:, tokens:, tool:), "server_estimated" ]
      end

      [ reported, "client" ]
    end

    def reported_cost(value)
      return nil if value.nil?

      number = BigDecimal(value.to_s, exception: false)
      raise Invalid, "cost_usd is not a number" if number.nil? || !number.finite?
      raise Invalid, "cost_usd is out of range" if number.negative? || number > MAX_COST

      number
    end

    def price(model:, tokens:, tool:)
      result = ModelPricingService.calculate_cost(
        tokens_in: tokens[:input].to_i,
        tokens_out: tokens[:output].to_i,
        cache_read_tokens: tokens[:cache_read].to_i,
        cache_write_tokens: tokens[:cache_write].to_i,
        model: model,
        tool: tool,
        organization: @pricing_organization
      )
      BigDecimal(result[:total_cost].to_s).clamp(0, MAX_COST)
    end

    def prompt_id(metadata)
      id = PROMPT_ID_KEYS.filter_map { |key| metadata[key].to_s.strip.presence }.first
      storable(id&.truncate(RecordMapper::MAX_STRING, omission: ""))
    end

    # The builder's time (each runtime has its own timestamp rules), with the same
    # bounds as Flow-made records.
    def occurred_at(value)
      time = value.is_a?(Time) ? value : Time.iso8601(value.to_s)
      raise Invalid, "record time is more than 5 minutes in the future" if time > @now + RecordMapper::MAX_FUTURE
      raise Invalid, "record time is older than 90 days" if time < @now - RecordMapper::MAX_AGE

      time.utc
    rescue ArgumentError, TypeError
      raise Invalid, "record time is not a valid timestamp"
    end

    def build_metadata(builder_metadata, record_id:, tool:, cost:, cost_source:)
      metadata = ContentFilter.filter_hash(
        builder_metadata.except(*ToolEvents::Upsert::RESERVED_METADATA_KEYS,
                                *ToolEvents::Upsert::COLUMN_MIRROR_METADATA_KEYS)
      )
      RecordMapper::RESOURCE_METADATA.each { |attr, key| put(metadata, key, @resource[attr]) }
      RecordMapper::RECORD_METADATA.each { |attr, key| put(metadata, key, @attrs.fetch(attr) { @resource[attr] }) }
      put(metadata, "aixle_flow_step_run_id", @resource["aixle_flow.step_run.id"]) unless metadata.key?("aixle_flow_step_run_id")
      put(metadata, "aixle_flow_agent_service_name", @resource["aixle_flow.agent.service.name"])

      # Server-stamped last: a client attribute can never override these.
      metadata.merge(
        DEDUP_KEY => record_id,
        "aixle_flow_cost_basis" => cost_basis(cost, cost_source, tool),
        "aixle_flow_ingest_format" => INGEST_FORMAT,
        "source_partner" => "aixle_flow",
        "aixle_flow_deployment_id" => @connector.config["flow_deployment_id"]
      )
    end

    # The billing views' basis (Billing::Adapters::PartnerUsageAdapter::BASIS_KEYS).
    def cost_basis(cost, cost_source, tool)
      return "unknown" if cost.nil?
      return "priced" if cost_source == "server_estimated"

      tool == "kiro" ? "credits" : "reported"
    end

    def put(metadata, key, value)
      return if value.nil?

      text = storable(value.is_a?(String) ? value : value.to_s)
      metadata[key] = text.truncate(RecordMapper::MAX_STRING, omission: "") if text
    end
  end
end
