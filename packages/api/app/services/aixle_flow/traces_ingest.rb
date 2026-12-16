# frozen_string_literal: true

module AixleFlow
  # Turns one OTLP ResourceSpans entry from Aixle Flow into tool_events (FLOW-358).
  #
  #   TracesIngest.call(connector:, resource_spans:)
  #     # => { accepted:, rejected:, skipped:, errors: [{ index:, reason: }] }
  #
  # Only Copilot CLI `chat` spans carry usage Insights counts (SpanMapper); the root
  # `invoke_agent` span of a turn gives its prompt and reply as events without usage, whose
  # text goes to the risk scan (AixleFlow::ContentScan) and never to the rows (task 08).
  # Every other span is skipped by design and not counted on the connection. A failed resource check rejects
  # the whole request (LogsIngest::ChunkRejected); a failed span check rejects that span
  # only. A database failure is not caught: the caller answers 5xx and Flow retries.
  # Re-sending is safe: rows are upserted on "span:<traceId>:<spanId>".
  class TracesIngest
    def self.call(connector:, resource_spans:)
      new(connector:, resource_spans:).call
    end

    def self.spans(resource_spans)
      Array(resource_spans["scopeSpans"]).flat_map do |scope|
        scope.is_a?(Hash) ? Array(scope["spans"]) : []
      end
    end

    def initialize(connector:, resource_spans:)
      @connector = connector
      @resource_spans = resource_spans
    end

    def call
      resource = LogsIngest.check_resource!(@resource_spans)
      attribution = Attribution.call(connector: @connector, resource_attributes: resource)

      rows, scans, errors, skipped = map_spans(resource, attribution)
      ids = persist(rows)
      ContentScan.call(connector: @connector, scans: scans, tool_event_ids: ids)
      log_result(resource, rows.size, skipped)
      BillingProjectionJob.enqueue_debounced(@connector.organization_id) if rows.any?

      { accepted: rows.size, rejected: errors.size, skipped: skipped, errors: errors }
    end

    private

    def map_spans(resource, attribution)
      rows = {}
      scans = {} # unique_value => { payload:, row: } for prompt / reply rows
      errors = []
      skipped = 0
      context = mapper_context(resource, attribution)

      self.class.spans(@resource_spans).each_with_index do |span, index|
        if SpanMapper.root_invoke_agent?(span, resource)
          SpanMapper.turn(record: span, **context).each do |row, payload|
            keep(rows, row)
            scans[row[:unique_value]] = { payload: payload, row: row }
          end
        else
          keep(rows, SpanMapper.call(record: span, **context))
        end
      rescue SpanMapper::Invalid => e
        errors << { index: index, reason: e.message } # safe-error: fixed literal reasons from the mappers
      rescue SpanMapper::Skipped
        skipped += 1
      end

      [ rows.values, scans, errors, skipped ]
    end

    # The last occurrence of a span in a request wins.
    def keep(rows, row)
      rows.delete(row[:unique_value])
      rows[row[:unique_value]] = row
    end

    def mapper_context(resource, attribution)
      organization = @connector.organization
      {
        resource_attributes: resource,
        parser_resource: RawRecordMapper.parser_resource(resource),
        attribution: attribution,
        user: attribution[:user_id] && User.find_by(id: attribution[:user_id]),
        connector: @connector,
        pricing_organization: ModelPricingOverride.where(organization: organization).exists? ? organization : nil
      }
    end

    # Returns { unique_value => tool_event_id } for the rows written.
    def persist(rows)
      return {} if rows.empty?

      ToolEvents::BatchConnectorUpsert.call(
        unique_key: RawRecordMapper::DEDUP_KEY,
        dedup_tool_name: "aixle_flow",
        ingest_channel: "partner",
        refresh_canonical_columns: true,
        records: rows
      )
    end

    def log_result(resource, accepted, skipped)
      Rails.logger.info(
        "[AixleFlow] event=traces_ingested connector_id=#{@connector.id} " \
        "agent_type=#{resource['aixle_flow.agent.type'].to_s.inspect} accepted=#{accepted} skipped=#{skipped}"
      )
    end
  end
end
