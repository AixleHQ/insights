# frozen_string_literal: true

module Scm
  # Idempotent upsert of one pull/merge-request tool_event, deduped per repository.
  #
  # ToolEvents::ConnectorUpsert keys its dedup row on (org, tool_name, event_type, unique_key,
  # unique_value) — no repository. A bare PR number therefore collapses PR #7 of repo A and PR #7
  # of repo B into one event and undercounts PRs. The dedup value is scoped as
  # "<repository_id>:<number>" instead (AIX-781: dedup by (repository_id, number)).
  #
  # Rows written before the scoping carry the bare number. When such a legacy dedup row belongs to
  # this repository's event, it is re-keyed in place, so the next sync updates the existing event
  # instead of inserting a second one (no double-counting). A legacy row owned by another
  # repository is left alone.
  #
  # occurred_at is the PR's created_at (the period a PR counts in; assumption comment 79074 on
  # card #12). ConnectorUpsert treats occurred_at as immutable, so a row first written with
  # another timestamp (rows synced before AIX-781 used updated_at at first sight) is re-dated
  # by deleting it and inserting it again under the same dedup key — the row is rebuilt entirely
  # from the provider payload, so nothing is lost.
  class PullRequestUpsert
    # Callers pass parsed provider timestamps; returns the occurred_at to bucket the PR by.
    def self.occurred_at(created_at:, updated_at:)
      parse_time(created_at) || parse_time(updated_at) || Time.current
    end

    def self.parse_time(value)
      return value if value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)
      return nil if value.blank?

      Time.zone.parse(value.to_s)
    end

    def self.call(repository:, unique_key:, number:, ingest_channel:, **attributes)
      new(repository:, unique_key:, number:, ingest_channel:, attributes:).call
    end

    def initialize(repository:, unique_key:, number:, ingest_channel:, attributes:)
      @repository = repository
      @unique_key = unique_key.to_s
      @number = number.to_s
      @ingest_channel = ingest_channel
      @attributes = attributes
    end

    def call
      ToolEvent.transaction do
        rekey_legacy_dedup!
        redate_stale_event!
        ToolEvents::ConnectorUpsert.call(
          unique_key: @unique_key,
          unique_value: scoped_value,
          ingest_channel: @ingest_channel,
          **@attributes,
          repository_id: @repository.id
        )
      end
    end

    private

    def scoped_value
      "#{@repository.id}:#{@number}"
    end

    def dedup_scope
      ConnectorEventDedup.where(
        organization_id: @attributes[:organization_id],
        tool_name: @attributes[:tool_name].to_s,
        event_type: @attributes[:event_type].to_s,
        unique_key: @unique_key
      )
    end

    def rekey_legacy_dedup!
      legacy = dedup_scope.find_by(unique_value: @number)
      return if legacy.nil?
      return unless ToolEvent.exists?(id: legacy.tool_event_id, repository_id: @repository.id)
      return if dedup_scope.exists?(unique_value: scoped_value)

      legacy.update_columns(unique_value: scoped_value, updated_at: Time.current)
    end

    # Drops the stored event (and its dedup row) when its occurred_at differs from the PR's
    # created_at, so ConnectorUpsert inserts it again with the right bucket date.
    def redate_stale_event!
      wanted = @attributes[:occurred_at]
      return if wanted.nil?

      dedup = dedup_scope.find_by(unique_value: scoped_value)
      return if dedup.nil?

      event = ToolEvent.find_by(id: dedup.tool_event_id)
      return if event.nil? || (event.occurred_at - wanted).abs < 1

      EventText.where(tool_event_id: event.id).delete_all
      event.destroy!
      dedup.delete
    end
  end
end
