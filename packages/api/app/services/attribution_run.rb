# frozen_string_literal: true

class AttributionRun
  COOLDOWN = 1.minute
  STALE_AFTER = 1.hour
  RESULT_KEYS = %i[correlated failed projects_correlated].freeze

  def initialize(organization)
    @organization = organization
  end

  def status
    return "running" if running?
    return "queued" if queued?

    "idle"
  end

  def in_progress?
    status != "idle"
  end

  def cooldown_until
    requested_at = @organization.attribution_requested_at
    requested_at + COOLDOWN if requested_at && requested_at > COOLDOWN.ago
  end

  def request!
    @organization.update_columns(attribution_requested_at: Time.current)
  end

  def start!
    @organization.update_columns(attribution_started_at: Time.current)
  end

  def finish!(result, error: nil)
    @organization.update_columns(
      attribution_finished_at: Time.current,
      attribution_last_result: result.to_h.slice(*RESULT_KEYS).merge(error: error)
    )
  end

  def as_json(*)
    {
      status: status,
      requested_at: @organization.attribution_requested_at&.iso8601,
      started_at: @organization.attribution_started_at&.iso8601,
      finished_at: @organization.attribution_finished_at&.iso8601,
      last_result: @organization.attribution_last_result,
      cooldown_until: cooldown_until&.iso8601
    }
  end

  private

  def running?
    started_at = @organization.attribution_started_at
    finished_at = @organization.attribution_finished_at
    started_at.present? && started_at > STALE_AFTER.ago && (finished_at.nil? || finished_at < started_at)
  end

  def queued?
    requested_at = @organization.attribution_requested_at
    started_at = @organization.attribution_started_at
    requested_at.present? && requested_at > STALE_AFTER.ago && (started_at.nil? || started_at < requested_at)
  end
end
