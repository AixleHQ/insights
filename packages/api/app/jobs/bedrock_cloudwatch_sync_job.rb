# frozen_string_literal: true

class BedrockCloudwatchSyncJob < ApplicationJob
  queue_as :connectors

  INITIAL_SYNC_WINDOW = 7.days
  BATCH_SIZE = 200

  def self.enqueue_all
    OrganizationConnector.active.by_type("bedrock").find_each do |c|
      perform_later(c.id)
    end
  end

  def perform(connector_id)
    @sync_started_at = Time.current
    @connector = OrganizationConnector.find(connector_id)
    @capture_text = prompt_capture_enabled?

    events = fetch_events
    total_synced = 0

    events.each_slice(BATCH_SIZE) do |batch|
      parsed_records = batch.filter_map { |event| parse_record(event) }
                             .select { |parsed| parsed.request_id.present? && parsed.occurred_at.present? }
      next if parsed_records.empty?

      records = parsed_records.map { |parsed| build_record(parsed) }
      event_ids_by_request_id = ToolEvents::BatchConnectorUpsert.call(
        unique_key: "request_id", records: records, ingest_channel: "cloudwatch"
      )
      total_synced += records.size

      capture_texts(parsed_records, event_ids_by_request_id) if @capture_text
    end

    @connector.mark_synced!(sync_started_at: @sync_started_at)
    Rails.logger.info("[BedrockCloudwatchSyncJob] Completed for connector #{connector_id} (#{total_synced} events)")
  rescue ActiveRecord::RecordNotFound
    Rails.logger.error("[BedrockCloudwatchSyncJob] Connector #{connector_id} not found")
  rescue StandardError => e
    Rails.logger.error("[BedrockCloudwatchSyncJob] Failed for connector #{connector_id}: #{e.message}")
    @connector&.mark_error!(e.message, sync_started_at: @sync_started_at)
    raise
  end

  private

  def fetch_events
    start_time = @connector.last_sync_at || INITIAL_SYNC_WINDOW.ago

    BedrockInvocationLogs::LogFetcher.call(connector: @connector, start_time: start_time, end_time: @sync_started_at)
  end

  def parse_record(event)
    BedrockInvocationLogs::RecordParser.call(
      event,
      region: @connector.config&.fetch("region", nil),
      resolve_s3_bodies: @capture_text
    )
  end

  def build_record(parsed)
    risk = BedrockInvocationLogs::RiskClassifier.call(parsed.request_text, parsed.response_text)

    {
      organization_id: @connector.organization_id,
      tool_name: "bedrock_api",
      event_type: parsed.request_text.present? ? "chat" : "completion",
      occurred_at: parsed.occurred_at,
      model: parsed.model_id,
      tokens_in: parsed.tokens_in,
      tokens_out: parsed.tokens_out,
      cost_usd: cost_for(parsed),
      unique_value: parsed.request_id,
      metadata: {
        request_id: parsed.request_id,
        message_id: parsed.message_id,
        connector_id: @connector.id,
        identity_arn: parsed.identity_arn,
        email: BedrockInvocationLogs::IdentityArnParser.call(parsed.identity_arn),
        inference_profile_arn: parsed.inference_profile_arn,
        cache_read_tokens: parsed.cache_read_tokens,
        cache_write_tokens: parsed.cache_write_tokens,
        risk_level: risk[:risk_level],
        risk_score: risk[:risk_score]
      }.compact
    }
  end

  def capture_texts(parsed_records, event_ids_by_request_id)
    parsed_records.each do |parsed|
      next if parsed.request_text.blank? && parsed.response_text.blank?

      tool_event_id = event_ids_by_request_id[parsed.request_id]
      next if tool_event_id.blank?

      persist_event_text(tool_event_id, parsed)
    end
  end

  def persist_event_text(tool_event_id, parsed)
    EventTexts::Persist.call(
      tool_event_id: tool_event_id,
      occurred_at: parsed.occurred_at,
      user_text: BedrockInvocationLogs::TextSanitizer.call(parsed.request_text),
      assistant_text: BedrockInvocationLogs::TextSanitizer.call(parsed.response_text),
      sanitizer_version: SanitizationPolicy.current&.version&.to_s
    )
  rescue StandardError => e
    Rails.logger.warn("[BedrockCloudwatchSyncJob] Failed to persist event text for tool_event #{tool_event_id}: #{e.message}")
  end

  def prompt_capture_enabled?
    val = ENV.fetch("AIXLE_INSIGHTS_PROMPT_CAPTURE", "false")
    val.to_s.downcase == "true" || val == "1"
  end

  def cost_for(parsed)
    return nil if parsed.model_id.blank?

    ModelPricingService.calculate_cost(
      tokens_in: parsed.tokens_in.to_i,
      tokens_out: parsed.tokens_out.to_i,
      model: parsed.model_id,
      organization: @connector.organization,
      cache_read_tokens: parsed.cache_read_tokens.to_i,
      cache_write_tokens: parsed.cache_write_tokens.to_i
    )[:total_cost]
  end
end
