# frozen_string_literal: true

class BedrockDedupJob
  include Sidekiq::Job

  sidekiq_options queue: "ai", retry: 3

  BATCH_SIZE = 200

  def perform(organization_id = nil)
    Rails.logger.info("[BedrockDedupJob] Starting cross-source Bedrock dedup...")

    stats = { organizations_processed: 0, events_checked: 0, events_merged: 0, errors: [] }

    organizations = organization_id ? Organization.where(id: organization_id) : Organization.all

    organizations.find_each do |org|
      result = dedup_organization_events(org)
      stats[:events_checked] += result[:checked]
      stats[:events_merged] += result[:merged]
      stats[:organizations_processed] += 1
    rescue StandardError => e
      stats[:errors] << { organization_id: org.id, error: e.message }
      Rails.logger.error("[BedrockDedupJob] Error deduping org #{org.slug}: #{e.message}")
    end

    Rails.logger.info(
      "[BedrockDedupJob] Completed. Processed: #{stats[:organizations_processed]}, " \
      "Checked: #{stats[:events_checked]}, Merged: #{stats[:events_merged]}, Errors: #{stats[:errors].size}"
    )
    stats
  end

  private

  def dedup_organization_events(org)
    min_confidence = OrganizationSetting.get(org, "min_attribution_confidence", default: AttributionJob::MIN_CONFIDENCE).to_f
    checked = 0
    merged = 0

    incomplete_scope(org).find_each(batch_size: BATCH_SIZE) do |event|
      checked += 1
      merged += 1 if dedup_event(event, min_confidence)
    end

    { checked: checked, merged: merged }
  end

  def incomplete_scope(org)
    ToolEvent
      .for_organization(org)
      .by_tool("bedrock_api")
      .where("metadata->>'dedup_checked_at' IS NULL")
  end

  def dedup_event(bedrock_event, min_confidence)
    result = ToolEvents::BedrockPackageDedupMatcher.call(bedrock_event)

    if result.matched_event.nil? || result.confidence < min_confidence
      return false if result.method.nil? && bedrock_event.user_id.blank?

      bedrock_event.update!(metadata: bedrock_event.metadata.merge("dedup_checked_at" => Time.current.iso8601))
      return false
    end

    merge_and_destroy!(bedrock_event: bedrock_event, matched_event: result.matched_event,
                        method: result.method, confidence: result.confidence)
    true
  end

  def merge_and_destroy!(bedrock_event:, matched_event:, method:, confidence:)
    metadata_updates = { "dedup_method" => method, "dedup_confidence" => confidence }
    metadata_updates["identity_arn"] = bedrock_event.metadata["identity_arn"] if bedrock_event.metadata["identity_arn"].present?
    metadata_updates["email"] = bedrock_event.metadata["email"] if bedrock_event.metadata["email"].present?
    metadata_updates["inference_profile_arn"] = bedrock_event.metadata["inference_profile_arn"] if bedrock_event.metadata["inference_profile_arn"].present?

    attrs = { metadata: matched_event.metadata.merge(metadata_updates) }
    attrs.merge!(authoritative_log_fields(bedrock_event)) if single_invocation_turn?(matched_event, method)

    matched_event.update!(attrs)
    destroy_bedrock_event!(bedrock_event)
  end

  def single_invocation_turn?(matched_event, method)
    return false unless method == "deterministic_message_id"

    ids = matched_event.metadata["message_ids"]
    ids.is_a?(Array) && ids.size == 1
  end

  def authoritative_log_fields(bedrock_event)
    attrs = {}
    attrs[:model] = bedrock_event.model if bedrock_event.model.present?
    attrs[:tokens_in] = bedrock_event.tokens_in if bedrock_event.tokens_in.present?
    attrs[:tokens_out] = bedrock_event.tokens_out if bedrock_event.tokens_out.present?
    attrs[:cost_usd] = bedrock_event.cost_usd if bedrock_event.cost_usd.present?
    attrs
  end

  def destroy_bedrock_event!(bedrock_event)
    ConnectorEventDedup.where(tool_event_id: bedrock_event.id).delete_all
    bedrock_event.destroy!
  end
end
