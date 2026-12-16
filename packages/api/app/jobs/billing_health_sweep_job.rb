# frozen_string_literal: true

# Runs Billing::HealthSweep for every organization (or one) after the daily billing
# projection, persisting/resolving BillingAnomaly rows. Idempotent (the sweep upserts).
class BillingHealthSweepJob
  include Sidekiq::Job

  sidekiq_options queue: "default", retry: 3

  def perform(organization_id = nil)
    errors = []

    organizations(organization_id).find_each do |org|
      Billing::HealthSweep.new(organization: org).call
    rescue StandardError => e
      Rails.logger.error("[BillingHealthSweepJob] Failed for org #{org.slug}: #{e.message}")
      errors << "#{org.slug}: #{e.message}"
    end

    return if errors.empty?

    # Re-raise so Sidekiq retries and the failure surfaces instead of being silently
    # swallowed (a swept org whose anomalies never persist would otherwise go unnoticed).
    raise "BillingHealthSweepJob failed for #{errors.size} org(s): #{errors.join('; ')}"
  end

  private

  def organizations(organization_id)
    organization_id ? Organization.where(id: organization_id) : Organization.all
  end
end
