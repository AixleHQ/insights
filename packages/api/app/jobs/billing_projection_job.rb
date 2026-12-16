# frozen_string_literal: true

# Projects billing_line_items from the usage and seat sources.
# Runs on a daily cron for all organizations and is enqueued after each provider sync
# job for the just-synced organization. Idempotent (see Billing::LineItemProjector),
# so overlapping cron + post-sync runs cannot double-count.
class BillingProjectionJob
  include Sidekiq::Job

  sidekiq_options queue: "default", retry: 3

  # Rolling window reprojected on each run. Wide enough to absorb late-arriving usage
  # (provider sync backfills up to ~7 days) and monthly seat cycles.
  DEFAULT_LOOKBACK_DAYS = 35

  # How long one enqueue suppresses further post-sync enqueues for the same org. A burst of
  # provider syncs finishing together would otherwise each enqueue a full whole-org
  # re-projection; one run already covers the burst.
  DEBOUNCE_TTL = 5.minutes

  # Enqueues a per-org projection unless one was enqueued within DEBOUNCE_TTL. Uses an
  # atomic Redis SET NX EX via Rails.cache; fails open (enqueues) if the cache is down,
  # since a missed projection is worse than a redundant one.
  def self.enqueue_debounced(organization_id)
    key = "billing_projection:debounce:#{organization_id}"
    acquired =
      begin
        Rails.cache.write(key, 1, unless_exist: true, expires_in: DEBOUNCE_TTL)
      rescue StandardError => e
        Rails.logger.warn("[BillingProjectionJob] debounce cache unavailable, enqueuing anyway: #{e.message}")
        true
      end
    perform_async(organization_id) if acquired
  end

  def perform(organization_id = nil, lookback_days = DEFAULT_LOOKBACK_DAYS)
    end_date = Date.current
    start_date = end_date - lookback_days.to_i
    errors = []

    organizations(organization_id).find_each do |org|
      project_organization(org, start_date, end_date)
    rescue StandardError => e
      Rails.logger.error("[BillingProjectionJob] Failed for org #{org.slug}: #{e.message}")
      errors << "#{org.slug}: #{e.message}"
    end

    return if errors.empty?

    # Re-raise so Sidekiq retries and the failure surfaces (a stale/missing-line-item org
    # would otherwise go unnoticed).
    raise "BillingProjectionJob failed for #{errors.size} org(s): #{errors.join('; ')}"
  end

  private

  def organizations(organization_id)
    organization_id ? Organization.where(id: organization_id) : Organization.all
  end

  def project_organization(org, start_date, end_date)
    written = Billing::LineItemProjector.call(
      organization: org, start_date: start_date, end_date: end_date
    )
    Rails.logger.info("[BillingProjectionJob] org=#{org.slug} rows=#{written} #{start_date}..#{end_date}")
  end
end
