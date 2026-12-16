# frozen_string_literal: true

module ToolEventAttributes
  extend ActiveSupport::Concern

  # metadata.aixle_flow_cost_basis -> display basis. `unknown` with a cost was priced by
  # Insights (server_estimated), so it reads as an estimate.
  COST_BASIS_BY_FLOW_BASIS = {
    "reported" => "reported",
    "priced" => "estimated",
    "credits" => "credit_based",
    "unknown" => "estimated"
  }.freeze

  # AIX-861: in a single-project Events view the controller passes the
  # project's contributor id set. An authored event whose author is not a
  # contributor is surfaced as Unattributed (user hidden, attribution label
  # "unattributed"). Absent the param (org-wide / multi-project / "none" view),
  # nothing is masked.
  def self.unattributed_in_project_view?(event, params)
    ids = params && params[:project_contributor_ids]
    return false if ids.nil? || event.user_id.blank?

    ids.exclude?(event.user_id)
  end

  included do
    attribute :input_tokens do |event|
      event.tokens_in
    end

    attribute :output_tokens do |event|
      event.tokens_out
    end

    attribute :cache_read_tokens do |event|
      event.cache_read_tokens
    end

    attribute :cache_write_tokens do |event|
      event.cache_write_tokens
    end

    attribute :cost_cents do |event|
      event.cost_usd ? (event.cost_usd * 100).round : nil
    end

    attribute :risk_level do |event|
      event.canonical_risk_level
    end

    # Attribution label for the Events actor column.
    # - "user": resolved to a person (user_id present).
    # - "pooled": reconciled org-level usage with no per-actor identity at all (e.g. Anthropic
    #   Workbench / OpenAI Playground rows carry a null api_key/user id) — there is nothing to
    #   correlate, so it never becomes a person.
    # - "organization": reconciled org-level usage that does carry an external key/user identity
    #   which simply is not mapped to a User yet (a shared or not-yet-linked key).
    # - "untracked": an Aixle Flow (partner) row with no matched person (US 45).
    # - "unknown": not reconciled and no user.
    attribute :attribution do |event|
      if ToolEventAttributes.unattributed_in_project_view?(event, params) then "unattributed"
      elsif event.user_id.present? then "user"
      elsif event.ingest_channel == "partner" then "untracked"
      elsif event.metadata&.dig("reconciled")
        event.metadata&.dig("external_user_id").present? ? "organization" : "pooled"
      else "unknown"
      end
    end

    # Cost basis of an Aixle Flow row: reported / estimated / credit_based. nil for every
    # non-partner row and when the cost is unknown (NULL), which the UI shows as "—".
    attribute :cost_basis do |event|
      next nil unless event.ingest_channel == "partner" && event.cost_usd

      ToolEventAttributes::COST_BASIS_BY_FLOW_BASIS.fetch(event.metadata&.dig("aixle_flow_cost_basis"), "estimated")
    end

    # Git author of an SCM event no member matched, so the UI can say whose commit it is while
    # still labelling it Unattributed. Gated on user_id (not on the serialized user) so an event
    # masked in a project view never exposes its author here.
    attribute :unmatched_author do |event|
      metadata = event.metadata || {}
      name = metadata["author_name"].presence
      login = metadata["github_author_login"].presence

      if event.user_id.nil? && UserToolAccount::CONNECTOR_TOOL_NAMES.include?(event.tool_name) && (name || login)
        { name: name, login: login }
      end
    end

    attribute :security_findings do |_event|
      []
    end

    attribute :correlation_method do |event|
      event.metadata&.dig("correlation_method")
    end

    attribute :correlation_confidence do |event|
      event.metadata&.dig("correlation_confidence")
    end

    attribute :subproduct do |event|
      event.metadata&.dig("subproduct")
    end

    attribute :ingest_channel do |event|
      event.ingest_channel
    end

    attribute :repo_correlation_confidence do |event|
      event.metadata&.dig("repo_correlation_confidence")
    end

    attribute :project_attribution_method do |event|
      event.metadata&.dig("project_attribution_method")
    end

    attribute :jira_ticket do |event|
      event.metadata&.dig("jira_ticket")
    end

    attribute :pr_number do |event|
      event.metadata&.dig("pr_number")
    end

    attribute :pr_url do |event|
      event.metadata&.dig("pr_url")
    end

    attribute :branch do |event|
      event.metadata&.dig("branch") || event.metadata&.dig("branch_name")
    end

    attribute :suggested_user do |event|
      candidate_id = event.metadata&.dig("candidate_user_id")
      next nil unless candidate_id

      user = params[:candidate_users]&.[](candidate_id)
      next nil unless user

      { id: user.id, email: user.email, name: user.name, avatarUrl: user.avatar_url }
    end
  end
end
