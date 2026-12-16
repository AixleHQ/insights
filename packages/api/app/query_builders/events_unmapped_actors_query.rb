# frozen_string_literal: true

class EventsUnmappedActorsQuery
  IDENTIFIER_SQL = <<~SQL.squish.freeze
    COALESCE(
      NULLIF(metadata->>'external_user_id', ''),
      NULLIF(metadata->>'github_author_login', ''),
      NULLIF(metadata->>'bitbucket_author_account_id', ''),
      NULLIF(metadata->>'assignee_id', ''),
      NULLIF(metadata->>'jira_assignee_account_id', '')
    )
  SQL

  def initialize(organization:)
    @organization = organization
  end

  def call
    rows.map do |tool_name, identifier, event_count, candidate_user_id|
      {
        identifier: identifier,
        tool_name: tool_name,
        event_count: event_count.to_i,
        candidate_user_id: candidate_user_id
      }
    end.sort_by { |row| -row[:event_count] }
  end

  private

  attr_reader :organization

  def rows
    organization.tool_events
      .where(user_id: nil)
      .where("#{IDENTIFIER_SQL} IS NOT NULL")
      .group("tool_name", Arel.sql(IDENTIFIER_SQL))
      .pluck(
        "tool_name",
        Arel.sql("#{IDENTIFIER_SQL} AS identifier"),
        Arel.sql("COUNT(*) AS event_count"),
        Arel.sql("MAX(metadata->>'candidate_user_id') AS candidate_user_id")
      )
  end
end
