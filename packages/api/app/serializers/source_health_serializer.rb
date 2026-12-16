# frozen_string_literal: true

# One row of the Sources panel health list (billing/health `sources[]`). Wraps the plain
# hashes built by Billing::SourceHealth. Keys stay snake_case: this payload ships inside
# the existing billing/health response, whose other keys are snake_case too.
class SourceHealthSerializer < BaseSerializer
  transform_keys :none

  %i[connector_id provider label state stale last_sync_at last_event_at last_error].each do |key|
    attribute(key) { |row| row[key] }
  end
end
