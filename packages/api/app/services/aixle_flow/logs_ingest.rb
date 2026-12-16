# frozen_string_literal: true

module AixleFlow
  # Turns one OTLP ResourceLogs chunk from Aixle Flow into tool_events.
  #
  #   LogsIngest.call(connector:, resource_log:)
  #     # => { accepted:, rejected:, skipped:, errors: [{ index:, reason: }] }
  #
  # A chunk may carry two formats (contract: "Raw agent OTLP"):
  # - Flow-made usage records (event.name = aixle_flow.llm_call) -> RecordMapper;
  # - the agents' own records, relayed as written -> RawRecordMapper. Records in a
  #   format Insights does not parse yet are skipped: not stored, not refused.
  #
  # A failed resource check rejects the whole chunk (ChunkRejected). A failed record
  # check rejects that record only. A database failure is NOT caught: it propagates so
  # the caller answers 5xx and Flow retries.
  class LogsIngest
    class ChunkRejected < StandardError; end

    SERVICE_NAME = "aixle-flow"

    def self.call(connector:, resource_log:)
      new(connector:, resource_log:).call
    end

    # Resource-level checks, callable before anything is consumed (quota).
    def self.check_resource!(resource_log)
      attrs = resource_attributes(resource_log)
      raise ChunkRejected, "service.name must be #{SERVICE_NAME}" unless attrs["service.name"] == SERVICE_NAME

      agent_type = attrs["aixle_flow.agent.type"]
      unless agent_type.is_a?(String) && agent_type.strip.present?
        raise ChunkRejected, "aixle_flow.agent.type missing"
      end

      session_id = attrs["aixle_flow.session.id"]
      raise ChunkRejected, "aixle_flow.session.id missing" unless session_id.is_a?(String) && session_id.strip.present?

      attrs
    end

    def self.resource_attributes(resource_log)
      resource = resource_log.is_a?(Hash) ? resource_log["resource"] : nil
      OtlpAttributes.to_h(resource.is_a?(Hash) ? resource["attributes"] : nil)
    end

    def self.log_records(resource_log)
      Array(resource_log["scopeLogs"]).flat_map do |scope|
        scope.is_a?(Hash) ? Array(scope["logRecords"]) : []
      end
    end

    # A Flow-made record names itself, by event name or by its call id.
    def self.llm_call_record?(record)
      return false unless record.is_a?(Hash)

      attrs = OtlpAttributes.to_h(record["attributes"])
      name = attrs["event.name"] || record["eventName"]
      name == RecordMapper::EVENT_NAME || attrs.key?(RecordMapper::DEDUP_KEY)
    end

    def initialize(connector:, resource_log:)
      @connector = connector
      @resource_log = resource_log
    end

    def call
      resource = self.class.check_resource!(@resource_log)
      attribution = Attribution.call(connector: @connector, resource_attributes: resource)

      result = map_records(resource, attribution)
      persist(result[:llm_calls], unique_key: RecordMapper::DEDUP_KEY)
      raw_ids = persist(result[:raw], unique_key: RawRecordMapper::DEDUP_KEY)
      # Risk classification and prompt capture of the agents' prompts, on the events just
      # written (FLOW-fix). Never fails the chunk.
      ContentScan.call(connector: @connector, scans: result[:scans], tool_event_ids: raw_ids)
      report_skipped(resource, result[:skipped])

      accepted = result[:llm_calls].size + result[:raw].size
      # Flow usage reaches the billing panels through the projector; debounced, with the
      # daily cron as backstop.
      BillingProjectionJob.enqueue_debounced(@connector.organization_id) if accepted.positive?

      { accepted: accepted, rejected: result[:errors].size, skipped: result[:skipped].values.sum, errors: result[:errors] }
    end

    private

    def map_records(resource, attribution)
      llm_calls = {}
      raw = {}
      scans = {} # aixle_flow.record.id => { payload:, row: } for records with prompt text
      errors = []
      skipped = Hash.new(0) # reason => count
      raw_context = raw_context(resource, attribution)

      self.class.log_records(@resource_log).each_with_index do |record, index|
        if self.class.llm_call_record?(record)
          keep_last(llm_calls, RecordMapper.call(record: record, resource_attributes: resource,
                                                 attribution: attribution, connector: @connector))
        else
          raw_mapper(resource).map(record: record, **raw_context).each do |row, payload|
            keep_last(raw, row)
            keep_scan(scans, row, payload)
          end
        end
      rescue RecordMapper::Invalid, RawRecordMapper::Invalid => e
        errors << { index: index, reason: e.message } # safe-error: fixed literal reasons from the mappers
      rescue RawRecordMapper::Skipped => e
        skipped[e.reason] += 1
      end

      { llm_calls: llm_calls.values, raw: raw.values, scans: scans, errors: errors, skipped: skipped }
    end

    # Flow's session records (FLOW-358) carry their own service name on the session's
    # resource: proxy log entries and transcript lines, each with its mapper.
    SESSION_RECORD_MAPPERS = {
      ProxyRecordMapper::SERVICE_NAME => "AixleFlow::ProxyRecordMapper",
      TranscriptRecordMapper::SERVICE_NAME => "AixleFlow::TranscriptRecordMapper"
    }.freeze

    def raw_mapper(resource)
      SESSION_RECORD_MAPPERS[resource["aixle_flow.agent.service.name"].to_s]&.constantize || RawRecordMapper
    end

    # Follows keep_last: the scan of an id is the one of its last occurrence, or none.
    def keep_scan(scans, row, payload)
      scans.delete(row[:unique_value])
      scans[row[:unique_value]] = { payload: payload, row: row } if payload
    end

    # The last occurrence of an id in a chunk wins, except for a running total (a Kiro
    # session's credits, FLOW-358), where the highest wins.
    def keep_last(rows, row)
      kept = rows[row[:unique_value]]
      return if kept && running_total(kept) > running_total(row)

      rows.delete(row[:unique_value])
      rows[row[:unique_value]] = row
    end

    def running_total(row)
      row.dig(:metadata, TranscriptRecordMapper::KIRO_TOTAL_KEY).to_f
    end

    def raw_context(resource, attribution)
      {
        resource_attributes: resource,
        parser_resource: RawRecordMapper.parser_resource(resource),
        attribution: attribution,
        user: attribution[:user_id] && User.find_by(id: attribution[:user_id]),
        connector: @connector,
        pricing_organization: pricing_organization
      }
    end

    # Pricing looks up the organization's overrides once per priced row; most organizations
    # have none, so check once per chunk and price without the lookup when there are none.
    def pricing_organization
      organization = @connector.organization
      ModelPricingOverride.where(organization: organization).exists? ? organization : nil
    end

    # Returns { unique_value => tool_event_id } for the rows written.
    def persist(rows, unique_key:)
      return {} if rows.empty?

      ToolEvents::BatchConnectorUpsert.call(
        unique_key: unique_key,
        dedup_tool_name: "aixle_flow",
        ingest_channel: "partner",
        refresh_canonical_columns: true,
        records: rows
      )
    end

    # Every skip is logged. Skips the owner should act on (a runtime or format Insights does
    # not read yet) are also counted on the connection (FLOW-358); records skipped by
    # design (no usage, e.g. Claude Code's raw API bodies) are not. Never fails the chunk.
    def report_skipped(resource, by_reason)
      total = by_reason.values.sum
      return if total.zero?

      agent = resource["aixle_flow.agent.type"].to_s
      Rails.logger.info(
        "[AixleFlow] event=raw_records_skipped connector_id=#{@connector.id} " \
        "agent_type=#{agent.inspect} " \
        "agent_service_name=#{resource['aixle_flow.agent.service.name'].to_s.inspect} count=#{total} " \
        "reasons=#{by_reason.map { |reason, count| "#{reason}:#{count}" }.join(',')}"
      )

      unreadable = by_reason.slice(*RawRecordMapper::UNREADABLE_REASONS)
      return if unreadable.empty?

      reason, = unreadable.max_by { |_, count| count }
      @connector.record_skipped!("#{reason}: #{agent.presence || 'unknown'}".truncate(200), unreadable.values.sum)
    rescue StandardError => e
      Rails.error.report(e, handled: true, context: { component: "aixle_flow", stage: "record_skipped" })
    end
  end
end
