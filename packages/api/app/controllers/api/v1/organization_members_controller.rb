# frozen_string_literal: true

module Api
  module V1
    class OrganizationMembersController < BaseController
      include TimezoneBucketing

      before_action :require_organization!
      before_action :set_membership, only: %i[
        show update destroy removal_preview stats events dashboard_stats cost_profile connected_principals member_heatmap prompt_insights member_daily_by_tool
        member_daily_by_model
      ]

      PROMPT_DIMENSION_TEXT = {
        strength: {
          structure:   "Well-formed, detailed prompts",
          context:     "Good context variety across event types",
          specificity: "Focused, concise requests"
        },
        opportunity: {
          structure:   "Add more structure to your prompts",
          context:     "Vary your usage across event types",
          specificity: "Try more targeted requests"
        }
      }.freeze

      # Query param for unbounded member dashboard / prompt_insights windows.
      PERIOD_ALL_TIME = "all_time"
      MEMBER_PERIOD_DAYS = {
        "7d" => 7,
        "30d" => 30,
        "90d" => 90
      }.freeze
      DEFAULT_MEMBER_PERIOD_DAYS = 30

      # GET /api/v1/organizations/:organization_id/members
      def index
        authorize! current_organization, to: :show?

        memberships = current_organization.organization_memberships
                                          .includes(:user)
                                          .order("users.name")

        # Allow filtering by role
        memberships = memberships.where(role: params[:role]) if params[:role].present?

        # Get usage stats for all users in this org in a single query
        user_ids = memberships.map { |m| m.user_id }

        range_start = member_stats_range_start
        scoped_events = range_start ? current_organization.tool_events.where(occurred_at: range_start..) : current_organization.tool_events

        visible_ids = Organizations::MemberStatsVisibility.call(
          user: current_user, organization: current_organization, user_ids: user_ids
        )
        stats_user_ids = visible_ids == Organizations::MemberStatsVisibility::ALL ? user_ids : visible_ids.to_a

        user_stats = scoped_events
          .where(user_id: stats_user_ids)
          .group(:user_id)
          .select(
            "user_id",
            "COALESCE(SUM(tokens_in), 0) + COALESCE(SUM(tokens_out), 0) as total_tokens",
            "COUNT(*) as total_events",
            "COALESCE(SUM(cost_usd), 0) as total_cost"
          )
          .index_by(&:user_id)

        last_active_by_user = current_organization.tool_events
          .where(user_id: user_ids)
          .group(:user_id)
          .maximum(:occurred_at)

        cli_connected_user_ids = MemberCliConnectionQuery.connected_user_ids(
          organization_id: current_organization.id,
          user_ids: user_ids
        )

        # Build response with stats
        data = memberships.map do |membership|
          stats = user_stats[membership.user_id]
          # Per-person figures reach only owners (US 10); others get null totals.
          totals =
            if stats_user_ids.include?(membership.user_id)
              {
                total_tokens: stats&.total_tokens&.to_i || 0,
                total_events: stats&.total_events&.to_i || 0,
                total_cost:   stats&.total_cost&.to_f  || 0.0
              }
            else
              { total_tokens: nil, total_events: nil, total_cost: nil }
            end
          OrganizationMembershipSerializer.new(membership).serializable_hash.merge(
            totals,
            last_active_at: last_active_by_user[membership.user_id]&.in_time_zone&.iso8601,
            cli_connected: cli_connected_user_ids.include?(membership.user_id)
          )
        end

        render json: { data: data }
      end

      # GET /api/v1/organizations/:organization_id/members/:id
      def show
        authorize! @membership
        render_resource(@membership, OrganizationMembershipSerializer)
      end

      # POST /api/v1/organizations/:organization_id/members
      def create
        @membership = current_organization.organization_memberships.new(membership_params)
        authorize! @membership

        if @membership.save
          OrganizationAuditLog.log(
            organization: current_organization,
            actor: current_user,
            action: "member.invited",
            resource: @membership,
            tracked_changes: { user_id: @membership.user_id, role: @membership.role },
            request: request
          )
          render_created(@membership, OrganizationMembershipSerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@membership.errors)
          }, status: :unprocessable_content
        end
      end

      # PATCH /api/v1/organizations/:organization_id/members/:id
      def update
        authorize! @membership

        old_role = @membership.role

        if @membership.update(membership_update_params)
          OrganizationAuditLog.log(
            organization: current_organization,
            actor: current_user,
            action: "member.role_changed",
            resource: @membership,
            tracked_changes: { user_id: @membership.user_id, before: old_role, after: @membership.role },
            request: request
          )
          render_resource(@membership, OrganizationMembershipSerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@membership.errors)
          }, status: :unprocessable_content
        end
      end

      # GET /api/v1/organizations/:organization_id/members/:id/removal_preview
      def removal_preview
        authorize! @membership

        preview = OrganizationMembershipRemovalService.preview(
          membership: @membership,
          actor: current_user
        )

        render json: {
          data: {
            sole_owner_projects: preview.sole_owner_projects.map { |p| { id: p.id, name: p.name } },
            new_owner: preview.new_owner && {
              id: preview.new_owner.id,
              name: preview.new_owner.name,
              email: preview.new_owner.email
            }
          }
        }
      end

      # DELETE /api/v1/organizations/:organization_id/members/:id
      def destroy
        authorize! @membership

        user_id = @membership.user_id
        role = @membership.role

        OrganizationMembershipRemovalService.call(
          membership: @membership,
          actor: current_user
        )

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "member.removed",
          resource: @membership,
          tracked_changes: { user_id: user_id, role: role },
          request: request
        )
        render_no_content
      rescue OrganizationMembershipRemovalService::Error => e
        render json: {
          error: "Unprocessable Entity",
          errors: [ { field: "base", message: e.message } ]
        }, status: :unprocessable_content
      rescue ActiveRecord::RecordInvalid => e
        render json: {
          error: "Unprocessable Entity",
          errors: format_validation_errors(e.record.errors)
        }, status: :unprocessable_content
      end

      # GET /api/v1/organizations/:organization_id/members/:id/stats
      def stats
        authorize! @membership
        user = @membership.user

        all_events = current_organization.tool_events.where(user_id: user.id)

        # Range-scoped events drive every metric and breakdown below. ?all_time=true
        # removes the bound; ?days=N is a rolling window (default 30). The "today /
        # this week / this month" cards are fixed windows independent of the range.
        range_start = member_stats_range_start
        events = range_start ? all_events.where("occurred_at >= ?", range_start) : all_events

        # Basic counts
        total_events = events.count
        total_cost = events.sum(:cost_usd)
        events_today = all_events.where("occurred_at >= ?", client_zone.now.beginning_of_day).count
        events_this_week = all_events.where("occurred_at >= ?", 1.week.ago).count
        events_this_month = all_events.where("occurred_at >= ?", 1.month.ago).count

        # Token totals
        total_tokens_in = events.sum(:tokens_in)
        total_tokens_out = events.sum(:tokens_out)
        total_tokens = events.sum(:tokens_total)

        # Tool breakdown with tokens
        tool_breakdown = events
          .group(:tool_name)
          .select(
            "tool_name as tool",
            "COUNT(*) as count",
            "SUM(cost_usd) as cost",
            "SUM(tokens_in) as tokens_in",
            "SUM(tokens_out) as tokens_out",
            "SUM(tokens_total) as tokens_total"
          )
          .order("count DESC")
          .map do |t|
            pricing = ModelPricingService.pricing_for_tool(t.tool)
            {
              tool: t.tool,
              count: t.count,
              cost: t.cost.to_f,
              tokens_in: t.tokens_in.to_i,
              tokens_out: t.tokens_out.to_i,
              tokens_total: t.tokens_total.to_i,
              price_per_million_input: pricing[:input],
              price_per_million_output: pricing[:output]
            }
          end

        most_used_tool = tool_breakdown.first&.dig(:tool)

        # Model breakdown with pricing
        model_breakdown = events
          .where.not(model: [ nil, "" ])
          .group(:model)
          .select(
            "model",
            "COUNT(*) as count",
            "SUM(cost_usd) as cost",
            "SUM(tokens_in) as tokens_in",
            "SUM(tokens_out) as tokens_out",
            "SUM(tokens_total) as tokens_total"
          )
          .order("count DESC")
          .map do |m|
            pricing = ModelPricingService.pricing_for_model(m.model)
            {
              model: m.model,
              count: m.count,
              cost: m.cost.to_f,
              tokens_in: m.tokens_in.to_i,
              tokens_out: m.tokens_out.to_i,
              tokens_total: m.tokens_total.to_i,
              price_per_million_input: pricing[:input],
              price_per_million_output: pricing[:output]
            }
          end

        # Daily activity for the selected range (drives the activity heatmap).
        daily_activity = events
          .group(date_sql)
          .select(
            "#{date_sql} as date",
            "COUNT(*) as count",
            "SUM(tokens_total) as tokens"
          )
          .map { |d| { date: d.date.to_s, count: d.count, tokens: d.tokens.to_i } }
          .sort_by { |d| d[:date] }

        # Projects this user is on (in this organization)
        projects = current_organization.projects
          .joins(:project_memberships)
          .where(project_memberships: { user_id: user.id })
          .select(:id, :name, :slug)
          .map { |p| { id: p.id, name: p.name, slug: p.slug } }

        # Also include projects with events even if not explicitly a member.
        # Uses full history so short ranges don't hide a member's projects.
        project_ids_from_events = all_events.where.not(project_id: nil).distinct.pluck(:project_id)
        projects_from_events = current_organization.projects
          .where(id: project_ids_from_events)
          .where.not(id: projects.map { |p| p[:id] })
          .select(:id, :name, :slug)
          .map { |p| { id: p.id, name: p.name, slug: p.slug, from_events: true } }

        all_projects = projects + projects_from_events

        # Organizations this user belongs to
        organizations = user.organization_memberships
          .includes(:organization)
          .map do |m|
            {
              id: m.organization.id,
              name: m.organization.name,
              slug: m.organization.slug,
              role: m.role,
              is_current: m.organization_id == current_organization.id
            }
          end

        # Tool accounts the user has connected (in this organization)
        tool_accounts = @membership.user_tool_accounts.map do |ta|
          {
            id: ta.id,
            tool_name: ta.tool_name,
            external_username: ta.external_username,
            connection_state: ta.connection_state
          }
        end

        render json: {
          # Basic stats
          total_events: total_events,
          total_cost: total_cost.to_f,
          events_today: events_today,
          events_this_week: events_this_week,
          events_this_month: events_this_month,
          most_used_tool: most_used_tool,

          # Token metrics
          tokens: {
            total_in: total_tokens_in.to_i,
            total_out: total_tokens_out.to_i,
            total: total_tokens.to_i
          },

          # Breakdowns
          tool_breakdown: tool_breakdown,
          model_breakdown: model_breakdown,
          daily_activity: daily_activity,

          # Related entities
          projects: all_projects,
          organizations: organizations,
          tool_accounts: tool_accounts
        }
      end

      # GET /api/v1/organizations/:organization_id/members/:id/events
      def events
        authorize! @membership
        user = @membership.user

        events = current_organization.tool_events
                                     .where(user_id: user.id)
                                     .includes(:user, :project)
        # Same default as GET /events: occurred_at DESC (not created_at / ingest time).
        events = ToolEventSortScope.new(scope: events, params: {}).call

        # Pagination
        page = (params[:page] || 1).to_i
        per_page = [ (params[:per_page] || 25).to_i, 100 ].min

        total = events.count
        events = events.offset((page - 1) * per_page).limit(per_page)

        render_collection(
          events,
          ToolEventSerializer,
          meta: {
            current_page: page,
            per_page: per_page,
            total_count: total,
            total_pages: (total.to_f / per_page).ceil
          }
        )
      end

      # GET /api/v1/organizations/:organization_id/members/:id/dashboard_stats
      def dashboard_stats
        authorize! @membership

        if params[:period] == PERIOD_ALL_TIME
          # No lower bound — aggregate all events; no previous-period comparison.
          base = member_events_base
          # Billed cost and commit count still need a concrete window start: use the member's
          # earliest event day (or today when they have none) so the "all time" window covers
          # the full data range without an unbounded query.
          current_start = base.minimum(:occurred_at)&.in_time_zone(client_zone)&.beginning_of_day || client_zone.now.beginning_of_day
          agg = base.select(Arel.sql(<<~SQL.squish)).take
            COUNT(*) AS curr_events,
            COALESCE(SUM(cost_usd), 0) AS curr_cost,
            COALESCE(SUM(tokens_in), 0) AS curr_in,
            COALESCE(SUM(tokens_out), 0) AS curr_out,
            COALESCE(SUM(cache_read_tokens), 0) AS curr_cache_read,
            COALESCE(SUM(cache_write_tokens), 0) AS curr_cache_write
          SQL
          curr_events      = agg.curr_events.to_i
          curr_cost        = agg.curr_cost.to_f
          curr_in          = agg.curr_in.to_i
          curr_out         = agg.curr_out.to_i
          curr_cache_read  = agg.curr_cache_read.to_i
          curr_cache_write = agg.curr_cache_write.to_i
          events_change = nil
          cost_change   = nil
          tokens_change = nil
          period_events = base
        else
          days = period_days(params[:period])

          current_start = (client_zone.now - days.days).beginning_of_day
          prev_start    = (client_zone.now - (days * 2).days).beginning_of_day
          quoted        = ActiveRecord::Base.connection.quote(current_start)

          # Single aggregate query covering both windows using PostgreSQL FILTER.
          # Uses >= / < boundary so the windows are non-overlapping (fixes the
          # original double-counting bug on the boundary day).
          base = member_events_base
            .where(occurred_at: prev_start..Time.current)

        agg = base.select(Arel.sql(<<~SQL.squish)).take
          COUNT(*) FILTER (WHERE occurred_at >= #{quoted}) AS curr_events,
          COUNT(*) FILTER (WHERE occurred_at <  #{quoted}) AS prev_events,
          COALESCE(SUM(cost_usd)   FILTER (WHERE occurred_at >= #{quoted}), 0) AS curr_cost,
          COALESCE(SUM(cost_usd)   FILTER (WHERE occurred_at <  #{quoted}), 0) AS prev_cost,
          COALESCE(SUM(tokens_in)  FILTER (WHERE occurred_at >= #{quoted}), 0) AS curr_in,
          COALESCE(SUM(tokens_in)  FILTER (WHERE occurred_at <  #{quoted}), 0) AS prev_in,
          COALESCE(SUM(tokens_out) FILTER (WHERE occurred_at >= #{quoted}), 0) AS curr_out,
          COALESCE(SUM(tokens_out) FILTER (WHERE occurred_at <  #{quoted}), 0) AS prev_out,
          COALESCE(SUM(cache_read_tokens)  FILTER (WHERE occurred_at >= #{quoted}), 0) AS curr_cache_read,
          COALESCE(SUM(cache_write_tokens) FILTER (WHERE occurred_at >= #{quoted}), 0) AS curr_cache_write
        SQL

        curr_events = agg.curr_events.to_i
        prev_events = agg.prev_events.to_i
        curr_cost   = agg.curr_cost.to_f
        prev_cost   = agg.prev_cost.to_f
        curr_in     = agg.curr_in.to_i
        prev_in     = agg.prev_in.to_i
        curr_out    = agg.curr_out.to_i
        prev_out    = agg.prev_out.to_i
        curr_cache_read  = agg.curr_cache_read.to_i
        curr_cache_write = agg.curr_cache_write.to_i
        curr_tokens = curr_in + curr_out
        prev_tokens = prev_in + prev_out

          events_change = prev_events > 0 ? ((curr_events - prev_events).to_f / prev_events * 100).round(1) : 0
          cost_change   = prev_cost   > 0 ? ((curr_cost   - prev_cost).to_f   / prev_cost   * 100).round(1) : 0
          tokens_change = prev_tokens > 0 ? ((curr_tokens - prev_tokens).to_f / prev_tokens * 100).round(1) : 0

          period_events = base.where(occurred_at: current_start..Time.current)
        end

        tool_breakdown = period_events
          .group(:tool_name)
          .select(<<~SQL.squish)
            tool_name,
            COUNT(*) as event_count,
            COALESCE(SUM(tokens_in), 0) as tokens_in,
            COALESCE(SUM(tokens_out), 0) as tokens_out,
            COALESCE(SUM(cache_read_tokens), 0) as cache_read_tokens,
            COALESCE(SUM(cache_write_tokens), 0) as cache_write_tokens,
            COALESCE(SUM(cost_usd), 0) as cost_usd
          SQL
          .order("event_count DESC")
          .map do |t|
            {
              tool_name:   t.tool_name,
              event_count: t.event_count.to_i,
              tokens_in:   t.tokens_in.to_i,
              tokens_out:  t.tokens_out.to_i,
              cache_read_tokens:  t.cache_read_tokens.to_i,
              cache_write_tokens: t.cache_write_tokens.to_i,
              cost_usd:    t.cost_usd.to_f
            }
          end

        model_breakdown = period_events
          .where.not(model: [ nil, "" ])
          .group(:model)
          .select(<<~SQL.squish)
            model,
            COUNT(*) as event_count,
            COALESCE(SUM(tokens_in), 0) as tokens_in,
            COALESCE(SUM(tokens_out), 0) as tokens_out,
            COALESCE(SUM(cache_read_tokens), 0) as cache_read_tokens,
            COALESCE(SUM(cache_write_tokens), 0) as cache_write_tokens,
            COALESCE(SUM(cost_usd), 0) as cost_usd
          SQL
          .order("event_count DESC")
          .map do |m|
            {
              model:       m.model,
              event_count: m.event_count.to_i,
              tokens_in:   m.tokens_in.to_i,
              tokens_out:  m.tokens_out.to_i,
              cache_read_tokens:  m.cache_read_tokens.to_i,
              cache_write_tokens: m.cache_write_tokens.to_i,
              cost_usd:    m.cost_usd.to_f
            }
          end

        render json: {
          total_events:          curr_events,
          # AI usage: Σ tool_events.cost_usd (token × rate estimate), unchanged.
          total_cost_usd:        curr_cost,
          # Billed: this member's share of the metered invoice, the SAME number
          # SpendQuery#by_user produces for this user_id (spec §3.1, invariant §5#10).
          # Org-level allocation — deliberately NOT project-scoped, so it ties to by_user.
          billed_cost_usd:       member_billed_cost_usd(current_start),
          # Commits authored by this member in the current window (spec §3.1 COMMITS KPI).
          # Real per-user count from Scm::ActivityQuery (commit tool_events attributed to the
          # member at ingest) — the same source as billing/commits_by_user. Only a count.
          commit_count:          member_commit_count(current_start),
          # Events with a non-trivial risk level in the current window (AIX-851).
          risk_alerts:           period_events.merge(ToolEvent.risky).distinct.count,
          # Seat has no source yet (AIX-250). Returned as null → frontend renders
          # "Coming soon"; never fabricated.
          seat_cost_usd:         nil,
          total_tokens_in:       curr_in,
          total_tokens_out:      curr_out,
          total_cache_read_tokens:  curr_cache_read,
          total_cache_write_tokens: curr_cache_write,
          events_change_percent: events_change,
          cost_change_percent:   cost_change,
          tokens_change_percent: tokens_change,
          tool_breakdown:        tool_breakdown,
          model_breakdown:       model_breakdown
        }
      end

      # GET /api/v1/organizations/:organization_id/members/:id/cost_profile?period=30d
      #
      # Personal "Your cost profile" (spec §3.2): the member's blended $/Mtok, premium share and
      # cache-hit rate, each beside the TEAM MEDIAN over active members. Individual values are
      # never exposed, only the median. Separate from dashboard_stats because the median needs
      # an org-wide pass that would make the cheap single-user query materially heavier.
      def cost_profile
        authorize! @membership

        query = member_spend_query
        mine  = query.user_summary(@membership.user_id)
        medians = team_cost_profile_medians(query)

        render json: {
          blended_cost_per_mtok: {
            value:       mine[:blended_cost_per_mtok],
            team_median: medians[:blended_cost_per_mtok]
          },
          premium_model_share: {
            value:       mine[:premium_pct],
            team_median: medians[:premium_pct]
          },
          cache_hit_rate: {
            value:       mine[:cache_hit_rate],
            team_median: medians[:cache_hit_rate]
          }
        }
      end

      # GET /api/v1/organizations/:organization_id/members/:id/connected_principals
      #
      # Personal "Connected Tools" (spec §3.7): the org-source identifiers for this user, each
      # with a class chip (runtime = event source, billing = invoice source).
      #
      # The billing_principals table (AIX-728/731) doesn't exist yet, so principals are
      # derived from the identity signals that already attribute spend: dominant correlation
      # method, connected UserToolAccounts, and the member's email. Deduped by (source_type,
      # identifier). Documented limitation until AIX-728/731.
      def connected_principals
        authorize! @membership

        render json: { data: Billing::MemberBillingPrincipals.new(
          organization: current_organization,
          membership: @membership,
          start_date: cost_profile_range[:start],
          end_date: cost_profile_range[:end]
        ).call }
      end

      # GET /api/v1/organizations/:organization_id/members/:id/prompt_insights?period=30d
      def prompt_insights
        authorize! @membership

        # Heuristic stub for AIX-120; replace with real LLM/Temporal scoring in follow-up ticket.
        # When doing so, extract scoring logic to app/services/prompt_quality_scorer.rb.
        # Structure is inflated by IDE-injected file context (system prompts, file reads) — user
        # prompt quality alone is not measurable from token counts. Document in follow-up scope.
        events = if params[:period] == PERIOD_ALL_TIME
          member_events_base
        else
          days = period_days(params[:period])
          member_events_base.where(occurred_at: (client_zone.now - days.days).beginning_of_day..Time.current)
        end

        # Aggregate with no GROUP BY always returns one row (COUNT(*) = 0 when empty) — agg is never nil.
        agg = events.select(Arel.sql(<<~SQL.squish)).take
          COUNT(*)                                   AS total_count,
          COALESCE(SUM(tokens_in), 0)                AS total_tokens_in,
          COALESCE(SUM(tokens_out), 0)               AS total_tokens_out,
          COUNT(DISTINCT event_type)                 AS distinct_event_types
        SQL

        return render json: {
          score: 0,
          dimensions: { structure: 0, context: 0, specificity: 0 },
          callouts: []
        } if agg.total_count.to_i == 0

        avg_tokens_in = agg.total_tokens_in.to_f / agg.total_count.to_i

        structure    = ([ [ avg_tokens_in / 200.0, 0 ].max, 1 ].min * 10).round(1)
        context      = ([ [ agg.distinct_event_types.to_f / 5.0, 0 ].max, 1 ].min * 10).round(1)
        tokens_in    = agg.total_tokens_in.to_i
        tokens_out   = agg.total_tokens_out.to_i
        specificity  = ([ [ tokens_out.to_f / [ tokens_in, 1 ].max, 0 ].max, 1 ].min * 10).round(1)

        score = ((structure + context + specificity) / 3.0).round(1)

        dimensions = [
          [ :structure,   structure   ],
          [ :context,     context     ],
          [ :specificity, specificity ]
        ]

        top_strength    = dimensions.max_by { |_, v| v }.first
        biggest_opp     = dimensions.min_by { |_, v| v }.first

        best_tool_row = events
          .group(:tool_name)
          .select("tool_name, COUNT(*) as event_count")
          .order("event_count DESC")
          .first

        callouts = [
          {
            type:  "strength",
            label: "Top Strength",
            text:  "#{top_strength.to_s.capitalize}: #{PROMPT_DIMENSION_TEXT[:strength][top_strength]}"
          },
          {
            type:  "tool",
            label: "Best Tool",
            text:  best_tool_row ? "#{best_tool_row.tool_name} · #{best_tool_row.event_count} events" : "No tool data"
          },
          {
            type:  "opportunity",
            label: "Biggest Opportunity",
            text:  "#{biggest_opp.to_s.capitalize}: #{PROMPT_DIMENSION_TEXT[:opportunity][biggest_opp]}"
          }
        ]

        render json: {
          score:      score,
          dimensions: { structure: structure, context: context, specificity: specificity },
          callouts:   callouts
        }
      end

      # GET /api/v1/organizations/:organization_id/members/:id/stats/heatmap
      def member_heatmap
        authorize! @membership

        data = member_events_base
          .where(occurred_at: 1.year.ago..Time.current)
          .group(date_sql)
          .select("#{date_sql} as date, COUNT(*) as count")
          .order("date ASC")
          .map { |r| { date: r.date.to_s, count: r.count.to_i } }

        render json: data
      end

      # GET /api/v1/organizations/:organization_id/members/:id/stats/daily_by_tool
      #
      # Personal "Usage by tool" (spec §3.4): weekly bars of this member's events, series per
      # tool (top 3 + "Other"). Mirrors StatsController#daily_by_tool's response shape, scoped
      # to the member via member_events_base.
      def member_daily_by_tool
        authorize! @membership

        result = member_usage_series(:tool_name)
        render json: { data: result[:data], tools: result[:keys], period: result[:period] }
      end

      # GET /api/v1/organizations/:organization_id/members/:id/stats/daily_by_model
      #
      # Personal "Usage by model": the Model side of the Tool | Model toggle on the member
      # dashboard. Same windowing and buckets as member_daily_by_tool, series per model
      # (top 3 + "Other"); events without a model are left out, as in StatsController#daily_by_model.
      def member_daily_by_model
        authorize! @membership

        result = member_usage_series(:model)
        render json: { data: result[:data], models: result[:keys], period: result[:period] }
      end

      private

      # Event counts of this member bucketed by day/week/month, one series per value of
      # `column` (top 3 by count + "Other"). Shared by member_daily_by_tool / _by_model.
      def member_usage_series(column)
        time_range = member_daily_by_tool_time_range

        trunc = case params[:period]
        when "month" then "month"
        when "week"  then "week"
        else              time_range.nil? ? "month" : "day"
        end

        events = member_events_base
        # model is free text and often blank; tool_name is a non-null enum.
        events = events.where.not(model: [ nil, "" ]) if column == :model
        events = events.where(occurred_at: time_range[:start]..time_range[:end]) unless time_range.nil?

        top_keys = events
          .group(column)
          .order(Arel.sql("COUNT(*) DESC"))
          .limit(3)
          .pluck(column)

        bucket_expr = period_trunc_sql(trunc)
        rows = events
          .group(bucket_expr, column)
          .select("#{bucket_expr} as bucket", "#{column} as series_key", "COUNT(*) as event_count")
          .order("bucket")

        date_map = {}
        rows.each do |row|
          date = row.bucket&.to_date&.iso8601
          next unless date

          date_map[date] ||= { date: date }
          key = top_keys.include?(row.series_key) ? row.series_key : "Other"
          date_map[date][key] = (date_map[date][key] || 0) + row.event_count
        end

        data = if time_range.nil?
          date_map.values.sort_by { |d| d[:date] }
        else
          DateBucketFiller.fill(
            start: time_range[:start], finish: time_range[:end],
            granularity: trunc, data_map: date_map
          )
        end

        { data: data, keys: top_keys + [ "Other" ], period: trunc }
      end

      # Resolves the start of the member-stats window. Returns nil for ?all_time=true
      # (no lower bound), otherwise a rolling window of ?days=N (default 30, clamped
      # 1..730) anchored to the start of the day in the client's timezone.
      def member_stats_range_start
        return nil if ActiveModel::Type::Boolean.new.cast(params[:all_time])

        days = (params[:days] || 30).to_i.clamp(1, 730)
        client_zone.now.beginning_of_day - (days - 1).days
      end

      def period_days(period)
        MEMBER_PERIOD_DAYS.fetch(period, DEFAULT_MEMBER_PERIOD_DAYS)
      end

      # Time window for member_daily_by_tool / _by_model. Mirrors StatsController#month_or_days_time_range:
      # ?all_time → nil, ?month=YYYY-MM → that month, else a rolling ?days window (default 30).
      # Client-zone anchored to match the timezone-aware SQL bucketing.
      def member_daily_by_tool_time_range
        return nil if ActiveModel::Type::Boolean.new.cast(params[:all_time])

        if params[:month].present?
          month = Date.strptime(params[:month], "%Y-%m")
          { start: month.beginning_of_month.in_time_zone(client_zone),
            end:   month.end_of_month.in_time_zone(client_zone).end_of_day }
        else
          days = (params[:days] || 30).to_i.clamp(1, 730)
          { start: (client_zone.now - days.days).beginning_of_day, end: client_zone.now.end_of_day }
        end
      rescue Date::Error, ArgumentError
        { start: (client_zone.now - 30.days).beginning_of_day, end: client_zone.now.end_of_day }
      end

      # This member's Billed cost for the current dashboard window: the SAME value
      # SpendQuery#by_user produces for this user_id (Σ cost_source=billed billing_line_items).
      # Reuses the by_user allocation path (via user_summary) — no second allocation.
      def member_billed_cost_usd(current_start)
        dashboard_spend_query(current_start).user_summary(@membership.user_id)[:billed_cost_usd]
      end

      # This member's commit count for the current dashboard window. Commits are tool_events
      # with event_type='commit' attributed to the member at ingest; Scm::ActivityQuery is the
      # same source billing/commits_by_user uses. Activity only — never summed as money.
      def member_commit_count(current_start)
        Scm::ActivityQuery.new(
          organization: current_organization,
          start_date: current_start.to_date,
          end_date: client_zone.now.to_date,
          user_id: @membership.user_id
        ).commits_by_user.sum { |row| row[:commit_count] }
      end

      # SpendQuery over the dashboard_stats current window (client-zone day-grained), matching
      # the events window so Billed and AI usage describe the same period.
      def dashboard_spend_query(current_start)
        @dashboard_spend_query ||= Billing::SpendQuery.new(
          organization: current_organization,
          start_date: current_start.to_date,
          end_date: client_zone.now.to_date
        )
      end

      # SpendQuery for the cost_profile window (?period=7d/30d/90d, default 30d).
      def member_spend_query
        @member_spend_query ||= Billing::SpendQuery.new(
          organization: current_organization,
          start_date: cost_profile_range[:start],
          end_date: cost_profile_range[:end]
        )
      end

      def cost_profile_range
        @cost_profile_range ||= begin
          days = period_days(params[:period])
          { start: (client_zone.now - days.days).to_date, end: client_zone.now.to_date }
        end
      end

      # Team median per cost-profile metric over active members (a by_user row with
      # tokens_in + tokens_out > 0, per spec §3.2). Only the median is returned, never
      # individual values; nil when no active member has the metric.
      #
      # Privacy floor: a tiny cohort leaks individuals (with 2 members the median IS their
      # average), so below MIN_COHORT_FOR_MEDIAN we return nil medians.
      #
      # Cached per (org, range) for 10 min: the org-wide pass is identical for every member
      # hitting the dashboard in the window, so one computation serves the whole team.
      MIN_COHORT_FOR_MEDIAN = 5

      def team_cost_profile_medians(query)
        Rails.cache.fetch(team_cost_profile_cache_key, expires_in: 10.minutes) do
          active_user_ids = query.by_user
            .select { |row| (row[:tokens_in].to_i + row[:tokens_out].to_i).positive? }
            .map { |row| row[:user_id] }

          if active_user_ids.size < MIN_COHORT_FOR_MEDIAN
            next { blended_cost_per_mtok: nil, premium_pct: nil, cache_hit_rate: nil }
          end

          summaries = active_user_ids.map { |uid| query.user_summary(uid) }

          {
            blended_cost_per_mtok: median(summaries.map { |s| s[:blended_cost_per_mtok] }),
            premium_pct:           median(summaries.map { |s| s[:premium_pct] }),
            cache_hit_rate:        median(summaries.map { |s| s[:cache_hit_rate] })
          }
        end
      end

      def team_cost_profile_cache_key
        range = cost_profile_range
        [ "cost_profile_medians", current_organization.id, range[:start].iso8601, range[:end].iso8601 ]
      end

      # Median of the non-nil values, nil when none. Even counts average the two middles.
      def median(values)
        sorted = values.compact.sort
        return nil if sorted.empty?

        mid = sorted.length / 2
        if sorted.length.odd?
          sorted[mid]
        else
          ((sorted[mid - 1] + sorted[mid]) / 2.0).round(6)
        end
      end

      # Returns the member's ToolEvent relation, optionally scoped to a project.
      # project_id is validated through the org to prevent cross-org data access.
      # Mirrors StatsController#scoped_events_base: "none" filters unattributed events.
      def member_events_base
        scope = current_organization.tool_events.where(user_id: @membership.user_id)
        project_id = Array.wrap(params[:project_id]).first.to_s.strip.presence

        case project_id
        when "none"
          scope.where(project_id: nil)
        when nil
          scope
        else
          scope.where(project_id: current_organization.projects.find(project_id).id)
        end
      end

      def set_membership
        @membership = current_organization.organization_memberships
          .where(id: params[:id]).or(
            current_organization.organization_memberships.where(user_id: params[:id])
          ).first!
      end

      def membership_params
        params.permit(:user_id, :role) # brakeman:ignore:MassAssignment - role is validated against ROLES whitelist
      end

      def membership_update_params
        params.permit(:role) # brakeman:ignore:MassAssignment - role is validated against ROLES whitelist
      end
    end
  end
end
