# frozen_string_literal: true

# Staging verification data for the Kiro interim rate (card 53). Every row carries
# metadata test_marker=card-53 so cleanup removes exactly what the seed created. Idempotent:
# a re-run clears the previous marked rows first. Events go through the real KiroEventBuilder
# + ToolEvents::Upsert so the $0.02 build path is exercised, plus one row left at the old
# $0.04/credit rate for the db90:reprice_kiro_events check.
class KiroInterimRateSeed
  MARKER = "card-53"
  FIXTURE = "spec/fixtures/otel/kiro-otlp-logs.json"
  OLD_RATE = 0.04

  class << self
    def seed!(org_slug)
      organization = Organization.find_by!(slug: org_slug)
      delete_marked(organization)

      user = organization.users.first
      resource_log = JSON.parse(Rails.root.join(FIXTURE).read).fetch("resourceLogs").first
      builder = OtelEvents::KiroEventBuilder.new(
        resource_attributes: OtelEvents::KiroEventBuilder.flat_record_attributes(resource_log.fetch("resource"))
      )
      stops = resource_log.fetch("scopeLogs").first.fetch("logRecords").select do |r|
        OtelEvents::KiroEventBuilder.flat_record_attributes(r)["event.name"] == "kiro_stop"
      end

      created = stops.map do |record|
        params = builder.call(record, organization: organization, user: user, project_id: nil).fetch(:event_params)
        params[:occurred_at] = Time.current.iso8601
        params[:metadata] = params[:metadata].merge("test_marker" => MARKER)
        ToolEvents::Upsert.call(params)[:tool_event]
      end

      old = created.first
      ToolEvents::Upsert.call(
        old.attributes.slice("organization_id", "user_id", "tool_name", "event_type", "model", "occurred_at", "ingest_channel")
          .symbolize_keys
          .merge(cost_usd: (old.metadata["kiro.credits"].to_f * OLD_RATE).round(6),
                 metadata: old.metadata.merge("seed_row" => "old_rate"))
      )
      reproject(organization)
      created.size + 1
    end

    def cleanup!(org_slug)
      organization = Organization.find_by!(slug: org_slug)
      count = delete_marked(organization)
      reproject(organization)
      count
    end

    private

    def delete_marked(organization)
      organization.tool_events.where(tool_name: "kiro").where("metadata->>'test_marker' = ?", MARKER).delete_all
    end

    def reproject(organization)
      Billing::LineItemProjector.call(organization: organization, start_date: 2.days.ago.to_date, end_date: Date.current)
    end
  end
end
