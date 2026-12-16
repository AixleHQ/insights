# frozen_string_literal: true

module AixleFlow
  # Validates one OTLP log record from Flow and maps it to a tool_events row for
  # ToolEvents::BatchConnectorUpsert. Pure: no database writes. Raises Invalid
  # (record rejected, others kept) with a reason that goes into partialSuccess.
  class RecordMapper
    class Invalid < StandardError; end

    EVENT_NAME = "aixle_flow.llm_call"
    DEDUP_KEY = "aixle_flow.llm_call.id"
    UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
    COST_BASES = %w[reported priced credits unknown].freeze
    FLOW_COST_BASES = %w[reported credits].freeze
    MAX_FUTURE = 5.minutes
    MAX_AGE = 90.days
    MAX_STRING = 512
    MAX_INT = 2_147_483_647
    MAX_COST = BigDecimal("9999.999999") # numeric(10,6)

    AGENT_TOOL_MAP = {
      "claude_code" => "claude_code",
      "codex" => "codex",
      "gemini_cli" => "gemini_cli",
      "kiro_cli" => "kiro",
      "cursor_cli" => "cursor",
      "copilot_cli" => "copilot_cli",
      "grok" => "grok",
      "antigravity_cli" => "antigravity"
    }.freeze
    CUSTOM_TOOL = "custom"

    # Resource attribute -> metadata key.
    RESOURCE_METADATA = {
      "aixle_flow.session.id" => "aixle_flow_session_id",
      "aixle_flow.session.type" => "aixle_flow_session_type",
      "aixle_flow.workflow_run.id" => "aixle_flow_workflow_run_id",
      "aixle_flow.company.id" => "aixle_flow_company_id",
      "aixle_flow.project.id" => "aixle_flow_project_id",
      "aixle_flow.project.name" => "aixle_flow_project_name"
    }.freeze
    # Record attribute -> metadata key (the record wins over the resource).
    RECORD_METADATA = {
      "aixle_flow.step_run.id" => "aixle_flow_step_run_id",
      "aixle_flow.granularity" => "aixle_flow_granularity",
      "aixle_flow.source" => "aixle_flow_source",
      "aixle_flow.credential.kind" => "aixle_flow_credential_kind",
      "gen_ai.provider.name" => "aixle_flow_gen_ai_provider"
    }.freeze

    def self.tool_name_for(agent_type)
      AGENT_TOOL_MAP.fetch(agent_type.to_s, CUSTOM_TOOL)
    end

    # @return [Hash] a BatchConnectorUpsert record
    def self.call(**kwargs)
      new(**kwargs).call
    end

    def initialize(record:, resource_attributes:, attribution:, connector:, now: Time.current)
      @record = record
      @resource = resource_attributes
      @attribution = attribution
      @connector = connector
      @now = now
      @attrs = OtlpAttributes.to_h(record["attributes"])
    end

    def call # rubocop:disable Metrics/MethodLength
      raise Invalid, "record is not an object" unless @record.is_a?(Hash)

      validate_event_name!
      uid = call_id
      model = request_model
      occurred_at = parse_time
      tokens = usage_tokens
      cost = flow_cost
      basis = cost_basis
      tool = self.class.tool_name_for(agent_type)
      priced_cost, cost_source = resolve_cost(basis:, cost:, model:, tokens:, tool:)

      {
        unique_value: uid,
        organization_id: @connector.organization_id,
        user_id: @attribution[:user_id],
        project_id: @attribution[:project_id],
        repository_id: @attribution[:repository_id],
        tool_name: tool,
        event_type: "api_request",
        model: model,
        tokens_in: tokens[:input],
        tokens_out: tokens[:output],
        tokens_total: total_tokens(tokens),
        cache_read_tokens: tokens[:cache_read],
        cache_write_tokens: tokens[:cache_write],
        cost_usd: priced_cost,
        cost_source: cost_source,
        duration_ms: integer_attr("aixle_flow.duration_ms"),
        occurred_at: occurred_at,
        metadata: build_metadata(uid:, basis:, tool:)
      }
    end

    private

    def agent_type
      @resource["aixle_flow.agent.type"]
    end

    def validate_event_name!
      name = @attrs["event.name"] || @record["eventName"]
      raise Invalid, "event.name must be #{EVENT_NAME}" unless name == EVENT_NAME
    end

    def call_id
      id = @attrs[DEDUP_KEY]
      raise Invalid, "#{DEDUP_KEY} is not a UUID" unless id.is_a?(String) && id.match?(UUID_FORMAT)

      id.downcase
    end

    def request_model
      raw = @attrs["gen_ai.request.model"]
      raise Invalid, "gen_ai.request.model missing" unless raw.is_a?(String) && raw.strip.present?

      ModelStringNormalizer.normalize(raw) || ModelStringNormalizer::UNKNOWN
    end

    def parse_time
      raw = @record["timeUnixNano"]
      nanos = case raw
      when Integer then raw
      when String then raw.match?(/\A\d+\z/) ? Integer(raw, 10) : nil
      end
      raise Invalid, "timeUnixNano is not a valid timestamp" if nanos.nil? || nanos <= 0

      seconds, remainder = nanos.divmod(1_000_000_000)
      time = Time.at(seconds, remainder / 1000, :microsecond).utc
      raise Invalid, "timeUnixNano is more than 5 minutes in the future" if time > @now + MAX_FUTURE
      raise Invalid, "timeUnixNano is older than 90 days" if time < @now - MAX_AGE

      time
    rescue RangeError, ArgumentError
      raise Invalid, "timeUnixNano is not a valid timestamp"
    end

    def usage_tokens
      {
        input: integer_attr("aixle_flow.usage.input_tokens"),
        output: integer_attr("aixle_flow.usage.output_tokens"),
        cache_read: integer_attr("aixle_flow.usage.cache_read_tokens"),
        cache_write: integer_attr("aixle_flow.usage.cache_write_tokens")
      }
    end

    # nil when omitted (unknown is not zero); an Integer >= 0 otherwise.
    def integer_attr(key)
      value = @attrs[key]
      return nil if value.nil?

      number = numeric(value, key)
      raise Invalid, "#{key} must be a whole number" unless number.frac.zero?
      raise Invalid, "#{key} is out of range" if number.negative? || number > MAX_INT

      number.to_i
    end

    def flow_cost
      value = @attrs["aixle_flow.cost.usd"]
      return nil if value.nil?

      number = numeric(value, "aixle_flow.cost.usd")
      raise Invalid, "aixle_flow.cost.usd is out of range" if number.negative? || number > MAX_COST

      number
    end

    def numeric(value, key)
      case value
      when Integer then BigDecimal(value)
      when Float
        raise Invalid, "#{key} is not a number" unless value.finite?

        BigDecimal(value.to_s)
      when String
        BigDecimal(value, exception: false)&.then { |n| n.finite? ? n : nil } || raise(Invalid, "#{key} is not a number")
      else
        raise Invalid, "#{key} is not a number"
      end
    end

    def cost_basis
      basis = @attrs["aixle_flow.cost.basis"].to_s
      COST_BASES.include?(basis) ? basis : "unknown"
    end

    def total_tokens(tokens)
      return nil if tokens[:input].nil? && tokens[:output].nil?

      tokens[:input].to_i + tokens[:output].to_i
    end

    # Plan decision 10. Returns [cost_usd, cost_source].
    def resolve_cost(basis:, cost:, model:, tokens:, tool:)
      return [ cost, "client" ] if cost && FLOW_COST_BASES.include?(basis)

      if model != ModelStringNormalizer::UNKNOWN && tokens_known?(tokens) && may_price?(basis, model)
        return [ price(model:, tokens:, tool:), "server_estimated" ]
      end

      [ cost, "client" ]
    end

    def tokens_known?(tokens)
      !tokens[:input].nil? || !tokens[:output].nil?
    end

    # A `priced` record is re-priced only when our table knows the model.
    def may_price?(basis, model)
      return true unless basis == "priced"

      ModelPricingService.known_model?(model, organization: @connector.organization)
    end

    def price(model:, tokens:, tool:)
      result = ModelPricingService.calculate_cost(
        tokens_in: tokens[:input].to_i,
        tokens_out: tokens[:output].to_i,
        cache_read_tokens: tokens[:cache_read].to_i,
        cache_write_tokens: tokens[:cache_write].to_i,
        model: model,
        tool: tool,
        organization: @connector.organization
      )
      BigDecimal(result[:total_cost].to_s)
    end

    def build_metadata(uid:, basis:, tool:)
      metadata = { DEDUP_KEY => uid, "aixle_flow_cost_basis" => basis }
      RESOURCE_METADATA.each { |attr, key| put(metadata, key, @resource[attr]) }
      RECORD_METADATA.each { |attr, key| put(metadata, key, @attrs.fetch(attr) { @resource[attr] }) }
      put(metadata, "aixle_flow_agent_type", agent_type) if tool == CUSTOM_TOOL

      # Server-stamped last: a client attribute can never override these.
      metadata.merge(
        "source_partner" => "aixle_flow",
        "aixle_flow_deployment_id" => @connector.config["flow_deployment_id"]
      )
    end

    def put(metadata, key, value)
      return if value.nil?

      text = value.is_a?(String) ? value : value.to_s
      metadata[key] = text.truncate(MAX_STRING, omission: "")
    end
  end
end
