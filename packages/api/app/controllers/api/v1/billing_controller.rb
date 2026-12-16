# frozen_string_literal: true

module Api
  module V1
    # Read-only billing spend API over billing_line_items. Aggregation responses are plain
    # JSON hashes (mirroring StatsController) — computed aggregates, not AR records. Money/token
    # fields are raw numerics; formatting happens on the frontend.
    class BillingController < BaseController
      before_action :require_organization!
      # Org owners pass org-wide; a project owner passes only with the ?project_id they own.
      before_action :authorize_billing_scope!, only: %i[
        summary by_provider coverage_by_connector by_model by_user by_project
        cost_commit_series reconciliation health trend
      ]

      # Default trend window when no explicit start_date is given.
      DEFAULT_TREND_DAYS = 30
      # Hard ceiling on the queryable span so a far-past start_date can't balloon day-grained
      # queries into a memory DoS. ~1 year covers every real dashboard view.
      MAX_RANGE_DAYS = 366

      # GET /api/v1/organizations/:organization_id/billing/summary
      # Optional ?project_id scopes Period totals to one project (only usage rows carry a
      # project_id, so seat/pool/cloud drop out and coverage_by_project is 1.0 by construction).
      def summary
        render json: spend_query.summary
      end

      # GET /api/v1/organizations/:organization_id/billing/by_provider
      def by_provider
        render json: { data: spend_query.by_provider }
      end

      # GET /api/v1/organizations/:organization_id/billing/coverage_by_connector
      def coverage_by_connector
        render json: { data: spend_query.coverage_by_connector }
      end

      # GET /api/v1/organizations/:organization_id/billing/by_model
      def by_model
        render json: { data: spend_query.by_model }
      end

      # GET /api/v1/organizations/:organization_id/billing/by_user
      def by_user
        render json: {
          data: spend_query.by_user,
          unattributed: spend_query.unattributed_breakdown
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/by_project
      def by_project
        render json: { data: spend_query.by_project }
      end

      # GET /api/v1/organizations/:organization_id/billing/commits
      # Day-grained commit activity (SCM tool_events) for the Activity tab overlay.
      # Optional ?project_id / ?user_id narrow the series. Commits are activity, not spend:
      # this only counts rows, never sums their cost_usd.
      def commits
        authorize! current_organization, to: :org_billing?
        render json: {
          data: activity_query.commits_by_day,
          unattributed_commits: activity_query.unattributed_commits,
          no_project_commits: activity_query.no_project_commits
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/commits_by_project
      def commits_by_project
        authorize! current_organization, to: :org_billing?
        render json: {
          data: activity_query.commits_by_project,
          no_project_commits: activity_query.no_project_commits
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/commits_by_user
      def commits_by_user
        authorize! current_organization, to: :org_billing?
        render json: {
          data: activity_query.commits_by_user,
          unattributed_commits: activity_query.unattributed_commits
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/prs_by_user
      # Pull/merge-request counts per member (tool_events with event_type=review). PRs are
      # activity, not spend: this only counts rows, never sums their cost_usd.
      def prs_by_user
        authorize! current_organization, to: :org_billing?
        render json: {
          data: ::Billing::PrsByUserSerializer.rows(activity_query.prs_by_user),
          unattributed_prs: activity_query.unattributed_prs
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/prs_by_project
      def prs_by_project
        authorize! current_organization, to: :org_billing?
        render json: {
          data: ::Billing::PrsByProjectSerializer.rows(activity_query.prs_by_project),
          no_project_prs: activity_query.no_project_prs
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/lines_by_user
      # Changed-line counts per member, summed from commit metadata additions/deletions.
      # Lines are activity, not spend: this sums line fields, never cost_usd. Budget-exhausted
      # commits contribute 0 lines and flip the row's partial flag.
      def lines_by_user
        authorize! current_organization, to: :org_billing?
        render json: {
          data: ::Billing::LinesByUserSerializer.rows(activity_query.lines_by_user),
          unattributed_lines: ::Billing::LineBucketSerializer.row(activity_query.unattributed_lines)
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/lines_by_project
      def lines_by_project
        authorize! current_organization, to: :org_billing?
        render json: {
          data: ::Billing::LinesByProjectSerializer.rows(activity_query.lines_by_project),
          no_project_lines: ::Billing::LineBucketSerializer.row(activity_query.no_project_lines)
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/features_by_project?project_id=
      # Per-ticket-ref activity for one project, parsed from commit messages and PR titles.
      # Activity only (commits, PRs, lines, participants): no spend is derived from it.
      def features_by_project
        authorize! current_organization, to: :org_billing?
        project_id = params.require(:project_id)
        render json: {
          data: ::Billing::FeatureSliceSerializer.rows(
            activity_query.features_by_project(project_id, allowed_keys: allowed_project_keys(project_id))
          )
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/cost_commit_series
      # Aligned per-day cost + commit counts with server-computed 0–100 indices for the
      # single-axis overlay chart. Optional ?project_id / ?user_id switch the cost source
      # (hybrid: billing_line_items, falling back to tool_events); cost_source names the
      # winner. Commits are activity — never summed into cost.
      def cost_commit_series
        render json: cost_commit_series_query.call
      end

      # GET /api/v1/organizations/:organization_id/billing/reconciliation
      # Per-provider billed-vs-derived divergence with an ok/warn/fail status ladder.
      def reconciliation
        render json: { data: spend_query.reconciliation }
      end

      # GET /api/v1/organizations/:organization_id/billing/health
      # Billing-health tab payload: reconciliation, persisted anomalies, and a
      # PASS/WARN/FAIL check summary derived from the active anomaly feed.
      def health
        # Anomalies have no project dimension (org/user/provider scopes only), so a
        # project-scoped call returns none rather than leaking org-wide anomalies.
        if params[:project_id].present?
          return render json: { reconciliation: spend_query.reconciliation, anomalies: [], checks: [] }
        end

        anomalies = BillingAnomaly.for_organization(current_organization).active.order(detected_at: :desc).limit(200)
        render json: {
          reconciliation: spend_query.reconciliation,
          anomalies: anomalies.map { |a| serialize_anomaly(a) },
          checks: health_checks(anomalies),
          sources: SourceHealthSerializer.new(
            Billing::SourceHealth.new(
              organization: current_organization, start_date: range[:start], end_date: range[:end]
            ).call
          ).serializable_hash
        }
      end

      # GET /api/v1/organizations/:organization_id/billing/trend
      def trend
        render json: { data: spend_query.trend, as_of: spend_query.trend_as_of }
      end

      # GET /api/v1/organizations/:organization_id/billing/users/:user_id
      # Per-user drill-down: spend breakdown + month-to-date forecast vs budget.
      def user_detail
        membership = member_membership!
        # Self-or-owner: a member may view their own billing detail (spec §4 "Billed/Share
        # visible only for self"); owners may view any member's. Not org-wide analytics.
        authorize! membership, to: :billing_detail?

        budget_cents = UserPersonalSettings.find_by(user_id: membership.user_id)&.monthly_budget_cents

        render json: {
          user: { id: membership.user.id, name: membership.user.name, email: membership.user.email },
          summary: spend_query.user_summary(membership.user_id),
          trend: spend_query.user_trend(membership.user_id),
          by_model: spend_query.user_by_model(membership.user_id),
          by_provider: spend_query.user_by_provider(membership.user_id),
          by_project: spend_query.user_by_project(membership.user_id),
          coverage_by_connector: spend_query.user_coverage_by_connector(membership.user_id),
          forecast: spend_query.user_forecast(membership.user_id, budget_cents: budget_cents)
        }
      end

      private

      # Org owners pass org-wide (any project_id, incl. unknown ones → empty data). Anyone else
      # needs an existing, visible project in this org that they own; every other case is 403
      # (no existence leak).
      def authorize_billing_scope!
        return if allowed_to?(:org_billing?, current_organization)

        if params[:project_id].present?
          project = authorized_scope(Project.all)
                      .where(organization: current_organization)
                      .find_by(id: params[:project_id])
          return authorize!(project, to: :project_billing?) if project
        end

        authorize! current_organization, to: :org_billing?
      end

      # One PASS/WARN/FAIL verdict per anomaly kind: FAIL if any critical, WARN if any
      # active, PASS otherwise. Verdicts are computed from the active feed, never hardcoded.
      def health_checks(anomalies)
        by_kind = anomalies.group_by(&:kind)
        BillingAnomaly::KINDS.map do |kind|
          rows = by_kind[kind] || []
          status = if rows.any? { |a| a.severity == "critical" }
            "FAIL"
          elsif rows.any?
            "WARN"
          else
            "PASS"
          end
          { kind: kind, status: status, count: rows.length }
        end
      end

      def serialize_anomaly(anomaly)
        {
          id: anomaly.id,
          kind: anomaly.kind,
          scope_type: anomaly.scope_type,
          scope_id: anomaly.scope_id,
          detail: anomaly.detail,
          cost_usd: anomaly.cost_usd&.to_f,
          severity: anomaly.severity,
          status: anomaly.status,
          detected_at: anomaly.detected_at.iso8601
        }
      end

      # Resolves the target member within the current org (404 for non-members).
      def member_membership!
        current_organization.organization_memberships.includes(:user).find_by!(user_id: params[:user_id])
      end

      # SpendQuery optionally narrowed by ?project_id and/or ?provider. Project scoping is safe
      # on every endpoint because authorize_billing_scope! only lets a non-org-owner through
      # with a project they own.
      def spend_query
        @spend_query ||= Billing::SpendQuery.new(
          organization: current_organization,
          start_date: spend_range[:start],
          end_date: spend_range[:end],
          project_id: params[:project_id].presence,
          provider: params[:provider].presence
        )
      end

      # SCM commit-activity rollups for the Activity tab. Optional ?project_id / ?user_id
      # narrow the counts to a single project or member.
      def activity_query
        @activity_query ||= Scm::ActivityQuery.new(
          organization: current_organization,
          start_date: range[:start],
          end_date: range[:end],
          project_id: params[:project_id].presence,
          user_id: params[:user_id].presence
        )
      end

      # Aligned cost + commit day series for the overlay chart. Same filters as activity.
      def cost_commit_series_query
        @cost_commit_series_query ||= Billing::CostCommitSeries.new(
          organization: current_organization,
          start_date: range[:start],
          end_date: range[:end],
          project_id: params[:project_id].presence,
          user_id: params[:user_id].presence,
          provider: params[:provider].presence
        )
      end

      # Connector-linked project keys for the given project (e.g. %w[AIX]) so feature-ref
      # parsing stays precise. nil when the project has no synced issues — the extractor then
      # falls back to generic matching + noise blocklist.
      def allowed_project_keys(project_id)
        keys = Issue.where(organization: current_organization, project_id: project_id)
                    .distinct.pluck(:provider_project_key)
        keys.compact.presence
      end

      # Resolves ?start_date / ?end_date (YYYY-MM-DD), defaulting to the last 30 days. Used by
      # the activity/series endpoints (commits / cost_commit_series), which build a dense
      # day-by-day spine and therefore require bounded, clamped dates.
      def range
        @range ||= begin
          today = Date.current
          start_date = parse_date(params[:start_date]) || (today - DEFAULT_TREND_DAYS)
          end_date = parse_date(params[:end_date]) || today
          # Clamp the span so a far-past start_date can't balloon day-grained queries
          # (e.g. CostCommitSeries#to_a) into hundreds of thousands of Date objects.
          start_date = [ start_date, end_date - MAX_RANGE_DAYS ].max
          { start: start_date, end: end_date }
        end
      end

      # Resolves ?start_date / ?end_date for the spend aggregation endpoints (summary / trend /
      # by_provider / by_model / by_project / by_user / reconciliation). Unlike #range, omitted
      # bounds stay nil here so "All Time" is a true unbounded aggregate rather than a silent
      # last-30-days window (AIX-831). Pure SUM/GROUP BY aggregates need no date spine, so
      # nil bounds are safe; SpendQuery#base skips the period filter when a bound is nil.
      def spend_range
        @spend_range ||= { start: parse_date(params[:start_date]), end: parse_date(params[:end_date]) }
      end

      def parse_date(value)
        return nil if value.blank?

        Date.iso8601(value.to_s)
      rescue ArgumentError
        nil
      end
    end
  end
end
