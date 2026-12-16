# frozen_string_literal: true

class BedrockAttributionJob
  include Sidekiq::Job

  sidekiq_options queue: "ai", retry: 3

  BATCH_SIZE = 200

  def perform(organization_id = nil)
    Rails.logger.info("[BedrockAttributionJob] Starting bedrock subproduct/project attribution...")

    stats = { organizations_processed: 0, events_updated: 0, errors: [] }

    organizations = organization_id ? Organization.where(id: organization_id) : Organization.all

    organizations.find_each do |org|
      stats[:events_updated] += attribute_organization_events(org)
      stats[:organizations_processed] += 1
    rescue StandardError => e
      stats[:errors] << { organization_id: org.id, error: e.message }
      Rails.logger.error("[BedrockAttributionJob] Error attributing org #{org.slug}: #{e.message}")
    end

    Rails.logger.info(
      "[BedrockAttributionJob] Completed. Processed: #{stats[:organizations_processed]}, " \
      "Updated: #{stats[:events_updated]}, Errors: #{stats[:errors].size}"
    )
    stats
  end

  private

  def attribute_organization_events(org)
    min_confidence = OrganizationSetting.get(org, "min_attribution_confidence", default: AttributionJob::MIN_CONFIDENCE).to_f
    updated = 0

    incomplete_scope(org).find_each(batch_size: BATCH_SIZE) do |event|
      updated += 1 if attribute_event(event, min_confidence)
    end

    updated
  end

  def incomplete_scope(org)
    ToolEvent
      .for_organization(org)
      .by_tool("bedrock_api")
      .where.not(user_id: nil)
      .where("metadata->>'subproduct' IS NULL OR project_id IS NULL OR model IS NULL")
  end

  def attribute_event(event, min_confidence)
    resolved = resolve_profile(event)
    metadata_updates = subproduct_updates(event, resolved)
    project_id = project_id_update(event, min_confidence, metadata_updates)
    model_updates = model_and_cost_updates(event, resolved)

    return false if metadata_updates.empty? && project_id.nil? && model_updates.empty?

    attrs = model_updates.dup
    attrs[:metadata] = event.metadata.merge(metadata_updates) if metadata_updates.any?
    attrs[:project_id] = project_id if project_id.present?

    event.update!(attrs)
    true
  end

  def resolve_profile(event)
    return nil if event.metadata["subproduct"].present? && event.model.present?

    connector = connector_for(event)
    return nil if connector.nil?

    BedrockInvocationLogs::SubproductResolver.call(
      inference_profile_arn: event.metadata["inference_profile_arn"],
      connector: connector
    )
  end

  def subproduct_updates(event, resolved)
    return {} if event.metadata["subproduct"].present? || resolved.nil? || resolved.subproduct.blank?

    { "subproduct" => resolved.subproduct }
  end

  def model_and_cost_updates(event, resolved)
    return {} if event.model.present? || resolved.nil? || resolved.model.blank?

    cost_usd = ModelPricingService.calculate_cost(
      tokens_in: event.tokens_in.to_i,
      tokens_out: event.tokens_out.to_i,
      model: resolved.model,
      organization: event.organization,
      cache_read_tokens: event.metadata["cache_read_tokens"].to_i,
      cache_write_tokens: event.metadata["cache_write_tokens"].to_i
    )[:total_cost]

    { model: resolved.model, cost_usd: cost_usd }
  end

  def project_id_update(event, min_confidence, metadata_updates)
    return nil if event.project_id.present?

    mapped_project_id = subproduct_mapped_project_id(event, metadata_updates)
    return mapped_project_id if mapped_project_id.present?

    result = BedrockInvocationLogs::RepoTimeCorrelator.call(
      organization_id: event.organization_id,
      user_id: event.user_id,
      occurred_at: event.occurred_at
    )
    metadata_updates["repo_correlation_confidence"] = result.confidence

    return nil unless result.project_id.present? && result.confidence >= min_confidence

    metadata_updates["project_attribution_method"] = "repo_time_correlation"
    result.project_id
  end

  def subproduct_mapped_project_id(event, metadata_updates)
    subproduct = metadata_updates["subproduct"] || event.metadata["subproduct"]
    project_id = BedrockInvocationLogs::SubproductProjectResolver.call(subproduct: subproduct, connector: connector_for(event))
    return nil if project_id.blank?

    metadata_updates["project_attribution_method"] = "subproduct_mapping"
    project_id
  end

  def connector_for(event)
    connector_id = event.metadata["connector_id"]
    return nil if connector_id.blank?

    OrganizationConnector.find_by(id: connector_id)
  end
end
