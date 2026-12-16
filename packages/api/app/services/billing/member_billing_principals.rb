# frozen_string_literal: true

module Billing
  # Derives the org-source identifiers by which the org recognizes a member (spec §3.7
  # "Connected Tools"). Each principal carries a source_type and a class chip: runtime (event
  # source) or billing (invoice source).
  #
  # LIMITATION: the canonical billing_principals table (AIX-728/731) doesn't exist yet, so
  # principals are derived from the identity signals that already attribute the member's spend:
  # connected UserToolAccounts, the dominant tool_events correlation_method, and the member's
  # email. Deduped by (source_type, identifier). Replace once billing_principals lands.
  class MemberBillingPrincipals
    # UserToolAccount.tool_name -> [source_type, klass]. Vendor keys and cloud roles are the
    # invoice source (billing); IDE/CLI ingest tools are the event source (runtime).
    TOOL_ACCOUNT_MAP = {
      "anthropic_api"   => [ "anthropic_api", "billing" ],
      "openai_api"      => [ "openai_api",    "billing" ],
      "gemini_api"      => [ "gemini_api",    "billing" ],
      "openrouter_api"  => [ "openrouter_api", "billing" ],
      "bedrock_api"     => [ "bedrock_role",  "billing" ],
      "github_copilot"  => [ "github_copilot", "billing" ],
      "cursor"          => [ "cursor_admin",  "runtime" ],
      "claude_code"     => [ "otel",          "runtime" ]
    }.freeze

    # correlation_method -> source_type for the OTEL/event-plane signals (all runtime).
    CORRELATION_SOURCE = {
      "email"     => "otel",
      "git_email" => "otel"
    }.freeze

    def initialize(organization:, membership:, start_date:, end_date:)
      @organization = organization
      @membership = membership
      @start_date = start_date
      @end_date = end_date
    end

    def call
      principals = []
      principals.concat(tool_account_principals)
      principals.concat(correlation_principals)
      principals << otel_email_principal if otel_email_principal

      principals
        .uniq { |p| [ p[:source_type], p[:identifier] ] }
        .sort_by { |p| [ p[:klass], p[:source_type] ] }
    end

    private

    attr_reader :organization, :membership, :start_date, :end_date

    def tool_account_principals
      membership.user_tool_accounts.filter_map do |account|
        mapping = TOOL_ACCOUNT_MAP[account.tool_name]
        next unless mapping

        source_type, klass = mapping
        identifier = account.external_user_id.presence || account.external_username.presence || account.tool_name
        { identifier: identifier, source_type: source_type, klass: klass }
      end
    end

    # OTEL/git identity signals seen on the member's own tool_events over the period.
    def correlation_principals
      methods = ToolEvent
        .for_organization(organization)
        .in_range(start_date.beginning_of_day, end_date.end_of_day)
        .where(user_id: membership.user_id)
        .where("metadata->>'correlation_method' IN (?)", CORRELATION_SOURCE.keys)
        .distinct
        .pluck(Arel.sql("metadata->>'correlation_method'"))

      methods.map do |method|
        { identifier: membership.user.email, source_type: CORRELATION_SOURCE.fetch(method), klass: "runtime" }
      end
    end

    # The member's email as the OTEL `user.email` resource attribute — the baseline runtime
    # identifier the org recognizes them by when OTEL is rolled out. Nil when no email.
    def otel_email_principal
      email = membership.user.email.presence
      return nil unless email

      { identifier: email, source_type: "otel", klass: "runtime" }
    end
  end
end
