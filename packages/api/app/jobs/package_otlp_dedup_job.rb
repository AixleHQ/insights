# frozen_string_literal: true

class PackageOtlpDedupJob
  include Sidekiq::Job

  sidekiq_options queue: "ai", retry: 3

  BATCH_SIZE = 200

  def perform(organization_id = nil)
    Rails.logger.info("[PackageOtlpDedupJob] Starting cross-channel package<->OTLP dedup...")

    stats = { organizations_processed: 0, events_checked: 0, events_merged: 0, errors: [] }

    organizations = organization_id ? Organization.where(id: organization_id) : Organization.all

    organizations.find_each do |org|
      result = dedup_organization_events(org)
      stats[:events_checked] += result[:checked]
      stats[:events_merged] += result[:merged]
      stats[:organizations_processed] += 1
    rescue StandardError => e
      stats[:errors] << { organization_id: org.id, error: e.message }
      Rails.logger.error("[PackageOtlpDedupJob] Error deduping org #{org.slug}: #{e.message}")
    end

    Rails.logger.info(
      "[PackageOtlpDedupJob] Completed. Processed: #{stats[:organizations_processed]}, " \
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
      .by_tool("claude_code")
      .ingested_via_otlp
      .where("metadata->>'dedup_checked_at' IS NULL")
  end

  def dedup_event(otlp_event, min_confidence)
    result = ToolEvents::PackageOtlpDedupMatcher.call(otlp_event)

    if result.matched_event.nil? || result.confidence < min_confidence
      otlp_event.update!(metadata: otlp_event.metadata.merge("dedup_checked_at" => Time.current.iso8601))
      return false
    end

    merge_and_destroy!(otlp_event: otlp_event, matched_event: result.matched_event,
                        method: result.method, confidence: result.confidence)
    true
  end

  def merge_and_destroy!(otlp_event:, matched_event:, method:, confidence:)
    metadata_updates = { "dedup_method" => method, "dedup_confidence" => confidence }

    if single_invocation_turn?(otlp_event, matched_event, method)
      survive_otlp!(otlp_event: otlp_event, matched_event: matched_event, metadata_updates: metadata_updates)
    else
      survive_package!(otlp_event: otlp_event, matched_event: matched_event, metadata_updates: metadata_updates)
    end
  end

  def survive_otlp!(otlp_event:, matched_event:, metadata_updates:)
    merged_metadata = matched_event.metadata
                                    .merge(otlp_event.metadata)
                                    .merge(metadata_updates)
                                    .merge("dedup_checked_at" => Time.current.iso8601)
    otlp_event.update!(metadata: merged_metadata)
    matched_event.destroy!
  end

  def survive_package!(otlp_event:, matched_event:, metadata_updates:)
    matched_event.update!(metadata: matched_event.metadata.merge(metadata_updates))
    otlp_event.destroy!
  end

  def single_invocation_turn?(otlp_event, matched_event, method)
    case method
    when "deterministic_request_id"
      ids = matched_event.metadata["request_ids"]
      ids.is_a?(Array) && ids.size == 1
    when "deterministic_prompt_id"
      message_ids = matched_event.metadata["message_ids"]
      return false unless message_ids.is_a?(Array) && message_ids.size == 1

      sibling_otlp_api_request_count(otlp_event) == 1
    else
      false
    end
  end

  def sibling_otlp_api_request_count(otlp_event)
    prompt_id = otlp_event.prompt_id
    return 1 if prompt_id.blank?

    ToolEvent.for_organization(otlp_event.organization)
             .by_tool("claude_code")
             .ingested_via_otlp
             .with_prompt_id(prompt_id)
             .where(model: otlp_event.model, event_type: "api_request")
             .count
  end
end
