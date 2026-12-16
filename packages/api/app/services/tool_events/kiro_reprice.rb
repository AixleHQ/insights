# frozen_string_literal: true

module ToolEvents
  # One-off re-price of Kiro events at the interim included-credit rate (US 37 / A18).
  # cost_usd is recomputed from the stored metadata["kiro.credits"], so it is idempotent and
  # reversible (re-run with another rate). Rows without credits and non-Kiro rows are never
  # touched. Batched per organization + day so a compressed hypertable chunk failing is
  # reported and skipped instead of aborting the run. Billing line items for the touched
  # days are re-projected afterwards (they upsert on the idempotency key: no duplicates).
  class KiroReprice
    Result = Struct.new(:candidates, :updated, :before_usd, :after_usd, :errors, keyword_init: true)

    COST_SQL = "ROUND((metadata->>'kiro.credits')::numeric * ?, 6)"
    NUMERIC_RE = '^[0-9]+(\.[0-9]+)?$'

    def self.call(...)
      new(...).call
    end

    def initialize(dry_run: true, rate: OtelEvents::KiroEventBuilder::USD_PER_INCLUDED_CREDIT)
      @dry_run = dry_run
      @rate = rate
    end

    def call
      result = Result.new(candidates: 0, updated: 0, before_usd: 0.0, after_usd: 0.0, errors: [])
      touched = Hash.new { |h, k| h[k] = [] }

      groups.each do |org_id, day|
        scope = candidates.where(organization_id: org_id).where("DATE(occurred_at) = ?", day)
        count = scope.count
        next if count.zero?

        result.candidates += count
        result.before_usd += scope.sum("COALESCE(cost_usd, 0)").to_f
        result.after_usd += scope.sum(Arel.sql(ToolEvent.sanitize_sql_array([ COST_SQL, rate ]))).to_f
        next if @dry_run

        begin
          result.updated += scope.update_all([ "cost_usd = #{COST_SQL}", rate ])
          touched[org_id] << day
        rescue ActiveRecord::StatementInvalid => e
          result.errors << "org=#{org_id} day=#{day}: #{e.message.lines.first.strip}"
        end
      end

      reproject(touched)
      result
    end

    private

    def rate
      BigDecimal(@rate.to_s)
    end

    # Kiro rows with usable credits whose stored cost differs from credits x rate.
    def candidates
      ToolEvent.where(tool_name: "kiro")
        .where("(metadata->>'kiro.credits') ~ ?", NUMERIC_RE)
        .where("cost_usd IS DISTINCT FROM #{COST_SQL}", rate)
    end

    def groups
      candidates.group(:organization_id, "DATE(occurred_at)").pluck(:organization_id, Arel.sql("DATE(occurred_at)"))
    end

    def reproject(touched)
      touched.each do |org_id, days|
        organization = Organization.find(org_id)
        Billing::LineItemProjector.call(organization: organization, start_date: days.min, end_date: days.max)
      end
    end
  end
end
