# frozen_string_literal: true

module Billing
  # Prorates a seat invoice across the days of its billing cycle so mid-cycle joins/leaves and
  # month-to-date accuracy no longer treat the whole invoice as landing on day one.
  #
  # ASSUMPTION (audit 0a7b30d3, item c): there's no explicit seat unit-price, so we treat the
  # connector's normalized cycle total AS the authoritative invoice and distribute it evenly
  # across the cycle's days, rescaled to sum to the invoice to the cent (guards float drift).
  # The stored cycle row keeps the full invoice; this proration is internal to forecasting/MTD.
  class SeatProration
    # invoice_usd distributed over [cycle_start, cycle_end] inclusive. Returns a hash with
    # the per-day cost and the rescaled daily series summing exactly to invoice_usd.
    # Optional `weights` (one per day) skew the split toward active days; all-zero or absent
    # weights fall back to an even split (AIX-844).
    def self.call(invoice_usd:, cycle_start:, cycle_end:, weights: nil)
      invoice = invoice_usd.to_f
      days = (cycle_end.to_date - cycle_start.to_date).to_i + 1
      days = 1 if days < 1

      daily = (invoice / days).round(6)
      weighted = weights if weights&.sum.to_f.positive?
      series = weighted ? weighted.map { |w| (invoice * w / weighted.sum).round(6) } : Array.new(days, daily)

      # Absorb rounding drift into the last billable day so Σ(series) == invoice to the cent.
      drift = (invoice - series.sum).round(6)
      drift_day = weighted ? weighted.rindex(&:positive?) : -1
      series[drift_day] = (series[drift_day] + drift).round(6)

      {
        days_in_cycle: days,
        daily_seat_cost_usd: daily,
        rescaled_total_usd: series.sum.round(6),
        daily_series: series
      }
    end
  end
end
