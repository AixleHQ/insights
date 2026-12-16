# frozen_string_literal: true

class AttributionJob
  include Sidekiq::Job

  sidekiq_options queue: "ai", retry: 3

  DEFAULT_BATCH_SIZE = 1000
  MIN_CONFIDENCE = 0.7

  def perform(organization_id = nil, options = {})
    Rails.logger.info("[AttributionJob] Starting event attribution...")

    batch_size = options["batch_size"] || DEFAULT_BATCH_SIZE
    min_confidence = options["min_confidence"] || MIN_CONFIDENCE
    scope = scope_options(options)

    stats = { organizations_processed: 0, events_attributed: 0, errors: [] }

    organizations = if organization_id
                      Organization.where(id: organization_id)
    else
                      Organization.all
    end

    organizations.find_each do |org|
      begin
        attributed = attribute_organization_events(org, batch_size, min_confidence, scope)
        stats[:organizations_processed] += 1
        stats[:events_attributed] += attributed
      rescue => e
        stats[:errors] << { organization_id: org.id, error: e.message }
        Rails.logger.error("[AttributionJob] Error attributing org #{org.slug}: #{e.message}")
      end
    end

    Rails.logger.info("[AttributionJob] Completed. Processed: #{stats[:organizations_processed]}, Attributed: #{stats[:events_attributed]}, Errors: #{stats[:errors].size}")
    stats
  end

  private

  # The hourly run covers CorrelationService::LOOKBACK (7 days). Billing syncs backfill up to
  # 90 days and their owner may join the org later, so a daily cron entry re-checks
  # provider_sync events over a longer window via "lookback_days" + "ingest_channel" (AIX-830).
  def scope_options(options)
    scope = {}
    scope[:since] = options["lookback_days"].to_i.days.ago if options["lookback_days"].present?
    scope[:ingest_channel] = options["ingest_channel"] if options["ingest_channel"].present?
    scope
  end

  def attribute_organization_events(org, batch_size, min_confidence, scope = {})
    org_threshold = OrganizationSetting.get(org, "min_attribution_confidence", default: min_confidence).to_f

    result = with_organization_lock(org) do
      run = AttributionRun.new(org)
      run.start!
      begin
        Ai::CorrelationService.correlate_unattributed(
          organization: org,
          batch_size: batch_size,
          min_confidence: org_threshold,
          **scope
        ).tap { |correlation| run.finish!(correlation) }
      rescue StandardError => e
        run.finish!({}, error: e.class.name)
        raise
      end
    end

    unless result
      Rails.logger.info("[AttributionJob] Org #{org.slug}: previous run still in progress, skipped")
      return 0
    end

    Rails.logger.info("[AttributionJob] Org #{org.slug}: Correlated #{result[:correlated]}, Failed #{result[:failed]}, " \
                      "Projects correlated #{result[:projects_correlated]}")

    result[:correlated]
  end

  def with_organization_lock(org)
    connection = ActiveRecord::Base.connection
    key = connection.quote("attribution_job:#{org.id}")
    return nil unless connection.select_value("SELECT pg_try_advisory_lock(hashtextextended(#{key}, 0))")

    begin
      yield
    ensure
      connection.select_value("SELECT pg_advisory_unlock(hashtextextended(#{key}, 0))")
    end
  end
end
