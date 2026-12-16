# frozen_string_literal: true

module Api
  module V1
    class ProjectsController < BaseController
      include TimezoneBucketing

      before_action :resolve_organization_from_params!, only: %i[index create]
      before_action :set_project, only: %i[show update destroy settings update_setting destroy_setting stats daily_by_tool commits_by_user stats_by_repository retention_policy update_retention_policy link_jira link_linear sync_issues unlink_issues favorite unfavorite]

      # GET /api/v1/projects
      # GET /api/v1/organizations/:organization_id/projects
      def index
        scope = authorized_scope(Project.all)

        # Scope to organization if provided
        projects =
          if params[:organization_id].present?
            scope.where(organization_id: current_organization.id)
          elsif params[:personal] == "true"
            scope.where(owner_id: current_user.id)
          else
            # Exclude org-scoped projects under inactive orgs; keep personal (nil org) projects.
            scope.where(organization_id: nil).or(
              scope.where(organization_id: Organization.active.select(:id))
            )
          end

        projects = projects.active if params[:active] == "true"
        projects = projects.order(:name)

        render_collection(
          projects,
          ProjectSerializer,
          serializer_params: ->(paginated) {
            memberships = current_user.project_memberships
                                      .where(project_id: paginated.map(&:id))
                                      .index_by(&:project_id)
            org_membership = current_organization &&
              current_user.organization_memberships.find_by(organization: current_organization)
            is_org_owner = org_membership&.owner? || false

            # Per-project aggregate scoping: org owners see full stats for all projects;
            # project owners and project viewers see full stats only for projects they own/view
            # (AIX-853, card #226). Export stays owner-only (AIX-819).
            # Use the already-loaded memberships map to avoid N+1 policy queries per project.
            full_view, restricted = paginated.partition { |p|
              is_org_owner || memberships[p.id]&.owner? || p.owner_id == current_user.id ||
                (org_membership.present? && memberships[p.id]&.role == "viewer")
            }
            full_stats = full_view.any? ? ProjectToolEventAggregates.for_project_ids(
              full_view.map(&:id), **aggregate_scope_for_projects(full_view)
            ) : {}
            restricted_stats = restricted.any? ? ProjectToolEventAggregates.for_project_ids(
              restricted.map(&:id), **aggregate_scope_for_projects(restricted),
              restrict_to_user_id: current_user.id
            ) : {}

            {
              project_aggregate_stats: full_stats.merge(restricted_stats),
              user_project_roles: memberships,
              is_org_owner: is_org_owner
            }
          }
        )
      end

      # GET /api/v1/projects/:id
      def show
        authorize! @project
        view_full = allowed_to?(:view_project_aggregates?, @project)
        stats = ProjectToolEventAggregates.for_project_ids(
          [ @project.id ],
          **aggregate_scope_for_project(@project),
          restrict_to_user_id: (view_full ? nil : current_user.id)
        )
        membership = current_user.project_memberships.find_by(project_id: @project.id)
        org_membership = @project.organization &&
          current_user.organization_memberships.find_by(organization_id: @project.organization_id)
        render_resource(
          @project,
          ProjectFullSerializer,
          serializer_params: {
            project_aggregate_stats: stats,
            user_project_roles: membership ? { @project.id => membership } : {},
            is_org_owner: org_membership&.owner? || false
          }
        )
      end

      # POST /api/v1/projects
      # POST /api/v1/organizations/:organization_id/projects
      def create
        @project = Project.new(project_params)

        # Set organization or owner based on context
        if params[:organization_id].present?
          @project.organization = current_organization
        else
          @project.owner = current_user
        end

        authorize! @project

        form = Api::V1::ProjectCreateForm.new(@project, current_user: current_user)

        if form.save
          log_project_created!
          stats = ProjectToolEventAggregates.for_project_ids(
            [ @project.id ],
            **aggregate_scope_for_project(@project)
          )
          render_created(@project, ProjectSerializer, serializer_params: { project_aggregate_stats: stats })
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(form.errors)
          }, status: :unprocessable_content
        end
      end

      # PATCH /api/v1/projects/:id
      def update
        authorize! @project

        form = Api::V1::ProjectUpdateForm.new(@project)

        if form.update(project_update_params)
          stats = ProjectToolEventAggregates.for_project_ids(
            [ @project.id ],
            **aggregate_scope_for_project(@project)
          )
          render_resource(@project, ProjectSerializer, serializer_params: { project_aggregate_stats: stats })
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(form.errors)
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/projects/:id
      def destroy
        authorize! @project
        ApplicationRecord.transaction do
          log_project_deleted!
          @project.destroy!
        end
        render_no_content
      rescue ActiveRecord::RecordNotDestroyed
        render json: {
          error: "Unprocessable Entity",
          errors: format_validation_errors(@project.errors)
        }, status: :unprocessable_content
      end

      # GET /api/v1/projects/:id/settings
      def settings
        authorize! @project, to: :settings?
        settings = @project.project_settings.order(:key)
        render json: {
          data: ProjectSettingSerializer.new(settings).serialize
        }
      end

      # PUT /api/v1/projects/:id/settings/:key
      def update_setting
        authorize! @project, to: :settings?

        setting = @project.project_settings.find_or_initialize_by(key: params[:key])
        action = setting.new_record? ? "settings.create" : "settings.update"
        old_value = setting.value
        setting.value = params[:value]

        if setting.save
          ProjectAuditLog.log(
            project: @project,
            actor: current_user,
            action: action,
            resource: setting,
            tracked_changes: { key: params[:key], before: old_value, after: setting.value },
            request: request
          )
          render_resource(setting, ProjectSettingSerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(setting.errors)
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/projects/:id/settings/:key
      def destroy_setting
        authorize! @project, to: :settings?

        setting = @project.project_settings.find_by!(key: params[:key])
        setting.destroy!

        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "settings.delete",
          resource: setting,
          tracked_changes: { key: params[:key], before: setting.value },
          request: request
        )

        render_no_content
      end

      # GET /api/v1/projects/:id/stats
      def stats
        authorize! @project, to: :show?
        view_full = allowed_to?(:view_project_aggregates?, @project)

        days = (params[:days] || 30).to_i
        time_range_start = (client_zone.now - days.days).beginning_of_day
        time_range_end = Time.current

        events = @project.tool_events.where(occurred_at: time_range_start..time_range_end)
        events = events.where(user: current_user) unless view_full

        daily_data = events
          .group(day_trunc_sql)
          .select(
            "#{day_trunc_sql} as day",
            "COUNT(*) as event_count",
            "SUM(cost_usd) as cost_usd"
          )
          .order("day")
          .map do |row|
            {
              date: row.day&.to_date&.iso8601,
              eventCount: row.event_count,
              costUsd: (row.cost_usd || 0).to_f
            }
          end

        prev_start = (client_zone.now - (2 * days).days).beginning_of_day
        prev_end   = time_range_start

        curr_count, curr_cost, curr_tokens_in, curr_tokens_out = events.pick(
          Arel.sql("COUNT(*)"),
          Arel.sql("COALESCE(SUM(cost_usd), 0)"),
          Arel.sql("COALESCE(SUM(tokens_in), 0)"),
          Arel.sql("COALESCE(SUM(tokens_out), 0)")
        )

        prev_scope = @project.tool_events.where(occurred_at: prev_start...prev_end)
        prev_scope = prev_scope.where(user: current_user) unless view_full
        prev_count, prev_cost = prev_scope.pick(
          Arel.sql("COUNT(*)"),
          Arel.sql("COALESCE(SUM(cost_usd), 0)")
        )

        render json: {
          daily: daily_data,
          totalEvents: curr_count,
          totalCost: curr_cost.to_f,
          totalTokensIn: curr_tokens_in.to_i,
          totalTokensOut: curr_tokens_out.to_i,
          previousPeriod: {
            totalEvents: prev_count,
            totalCost: prev_cost.to_f
          }
        }
      end

      # GET /api/v1/projects/:id/stats/daily_by_tool
      def daily_by_tool
        authorize! @project, to: :show?
        view_full = allowed_to?(:view_project_aggregates?, @project)

        granularity = params[:granularity].presence_in(%w[day month]) || "day"
        days = (params[:days] || 30).to_i.clamp(1, 365)
        time_range_start = (client_zone.now - days.days).beginning_of_day
        time_range_end = client_zone.now

        events = @project.tool_events.where(occurred_at: time_range_start..time_range_end)
        events = events.where(user: current_user) unless view_full

        # Get top tools by total event count
        top_tools = events
          .group(:tool_name)
          .order(Arel.sql("COUNT(*) DESC"))
          .limit(3)
          .pluck(:tool_name)

        trunc = granularity == "month" ? "month" : "day"
        bucket_expr = period_trunc_sql(trunc)

        bucketed_tool_data = events
          .group(bucket_expr, :tool_name)
          .select(
            "#{bucket_expr} as bucket",
            "tool_name",
            "COUNT(*) as event_count"
          )
          .order("bucket")

        # Transform into chart-friendly format
        date_map = {}
        bucketed_tool_data.each do |row|
          date = row.bucket&.to_date&.iso8601
          next unless date

          date_map[date] ||= { date: date }
          tool_key = top_tools.include?(row.tool_name) ? row.tool_name : "Other"
          date_map[date][tool_key] ||= 0
          date_map[date][tool_key] += row.event_count
        end

        filled = DateBucketFiller.fill(
          start: time_range_start,
          finish: time_range_end,
          granularity: granularity,
          data_map: date_map
        )

        render json: {
          data: filled,
          tools: top_tools + [ "Other" ],
          granularity: granularity
        }
      end

      # GET /api/v1/projects/:id/stats/commits_by_user
      def commits_by_user
        authorize! @project, to: :view_per_person_stats?

        days = (params[:days] || 30).to_i
        since = (client_zone.now - days.days).beginning_of_day

        rows = @project.tool_events
          .where(event_type: "commit")
          .where(occurred_at: since..)
          .where.not(user_id: nil)
          .group(:user_id)
          .select("user_id, COUNT(*) as commit_count, MAX(occurred_at) as last_commit_at")

        user_ids = rows.map(&:user_id)
        users_by_id = User.where(id: user_ids).index_by(&:id)

        data = rows.map do |row|
          user = users_by_id[row.user_id]
          {
            userId: row.user_id,
            name: user&.name,
            email: user&.email,
            avatarUrl: user&.avatar_url,
            commitCount: row.commit_count,
            lastCommitAt: row.last_commit_at&.iso8601
          }
        end

        # AIX-861: commits authored by non-contributors collapse into Unattributed.
        data = Projects::UnattributedFolder.call(
          data, Projects::ContributorUserIds.call(@project),
          user_id_key: :userId, sum_keys: %i[commitCount],
          unattributed_overrides: { name: "Unattributed", email: nil, avatarUrl: nil, lastCommitAt: nil }
        ).sort_by { |d| -d[:commitCount] }

        paged = paginate(Kaminari.paginate_array(data))
        render json: { data: paged, meta: pagination_meta(paged) }
      end

      # GET /api/v1/projects/:id/stats/by_repository
      def stats_by_repository
        authorize! @project, to: :view_project_usage?

        days = (params[:days] || 30).to_i.clamp(1, 365)
        range_start = (client_zone.now - days.days).beginning_of_day
        range_end = client_zone.now

        # Union of repos this project owns (primary) and repos linked for
        # visibility only. Linked repos' events carry the primary project's id,
        # so aggregate by repository_id rather than project_id.
        repo_ids = (@project.repositories.pluck(:id) + @project.linked_repositories.pluck(:id)).uniq

        stats = ProjectToolEventAggregates.by_repository_ids(
          repository_ids: repo_ids,
          range: range_start..range_end,
          **aggregate_scope_for_project(@project)
        )

        primary_ids = @project.repositories.where(id: stats.map(&:repository_id)).pluck(:id).to_set
        repos_by_id = Repository.where(id: stats.map(&:repository_id)).includes(:project).index_by(&:id)

        data = stats.map do |stat|
          repo = repos_by_id[stat.repository_id]
          primary = primary_ids.include?(stat.repository_id)
          {
            repositoryId: stat.repository_id,
            name: repo&.name,
            fullName: repo&.full_name,
            gitRemoteUrl: repo&.git_remote_url,
            isPrimary: primary,
            linked: !primary,
            # Current primary project (see ProjectRepository counting rule).
            primaryProject: repo&.project && { id: repo.project.id, name: repo.project.name },
            eventCount: stat.event_count,
            tokensTotal: stat.tokens_total,
            costUsd: stat.total_cost_usd,
            lastEventAt: stat.last_event_at&.iso8601
          }
        end

        # Totals cover primary rows only: linked rows are visibility-only and
        # are never added to this project's totals.
        primary_rows = data.select { |r| r[:isPrimary] }
        totals = {
          eventCount: primary_rows.sum { |r| r[:eventCount] },
          tokensTotal: primary_rows.sum { |r| r[:tokensTotal] },
          costUsd: primary_rows.sum { |r| r[:costUsd] }
        }

        render json: { data: data, meta: { totals: totals } }
      end

      # POST /api/v1/projects/:id/link_jira
      def link_jira
        authorize! @project, to: :link_jira?

        connector_id     = params.require(:connector_id)
        jira_project_key = params.require(:jira_project_key)

        unless jira_project_key.match?(/\A[A-Z][A-Z0-9_]{1,9}\z/)
          return render json: { error: "Invalid Jira project key format" }, status: :unprocessable_content
        end

        # Verify connector belongs to the same org as the project (prevents cross-org injection)
        connector = @project.organization.organization_connectors.find(connector_id)

        ApplicationRecord.transaction do
          @project.project_settings.find_or_initialize_by(key: "jira_connector_id").update!(value: connector.id.to_s)
          @project.project_settings.find_or_initialize_by(key: "jira_project_key").update!(value: jira_project_key)
          @project.project_settings.where(key: %w[linear_connector_id linear_project_id linear_project_name]).destroy_all
          # Sync jobs only upsert — issues from a previously linked provider project
          # would otherwise linger alongside the newly synced ones.
          @project.issues.delete_all
          @project.update_column(:issues_synced_at, nil)
        end

        render json: { data: { linked: true } }
      end

      # POST /api/v1/projects/:id/link_linear
      def link_linear
        authorize! @project, to: :link_linear?

        connector_id = params.require(:connector_id)
        linear_project_id = params.require(:linear_project_id)
        linear_project_name = params.require(:linear_project_name)

        connector = @project.organization.organization_connectors.find(connector_id)
        if connector.connector_type != "linear"
          return render json: { error: "Connector must be a Linear integration" }, status: :unprocessable_content
        end

        ApplicationRecord.transaction do
          @project.project_settings.find_or_initialize_by(key: "linear_connector_id").update!(value: connector.id.to_s)
          @project.project_settings.find_or_initialize_by(key: "linear_project_id").update!(value: linear_project_id)
          @project.project_settings.find_or_initialize_by(key: "linear_project_name").update!(value: linear_project_name)
          @project.project_settings.where(key: %w[jira_connector_id jira_project_key]).destroy_all
          # Sync jobs only upsert — issues from a previously linked provider project
          # would otherwise linger alongside the newly synced ones.
          @project.issues.delete_all
          @project.update_column(:issues_synced_at, nil)
        end

        render json: { data: { linked: true } }
      end

      # POST /api/v1/projects/:id/sync_issues
      # Enqueues the issue sync job and returns 202 immediately. Clients should
      # poll the connector's last_synced_at to detect when the sync completes.
      def sync_issues
        authorize! @project, to: :sync_issues?

        jira_connector_id = @project.project_settings.find_by(key: "jira_connector_id")&.value
        linear_connector_id = @project.project_settings.find_by(key: "linear_connector_id")&.value
        connector_id = jira_connector_id.presence || linear_connector_id.presence
        return render json: { error: "No issue provider linked" }, status: :unprocessable_content if connector_id.blank?

        connector = @project.organization.organization_connectors.find(connector_id)
        case connector.connector_type
        when "jira"
          JiraSyncJob.perform_later(connector.id, "sync", project_id: @project.id)
        when "linear"
          LinearSyncJob.perform_later(connector.id, "sync", project_id: @project.id)
        else
          return render json: { error: "Unsupported issue provider" }, status: :unprocessable_content
        end

        render json: { data: { queued: true } }, status: :accepted
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Connector not found" }, status: :not_found
      rescue StandardError => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      # DELETE /api/v1/projects/:id/unlink_issues
      def unlink_issues
        authorize! @project, to: :unlink_issues?

        # TODO(AIX-791): In-flight sync race — a queued JiraSyncJob/LinearSyncJob that
        # upserts after this transaction completes will re-create issues with no follow-up
        # cleanup. The same race exists on re-link. Deferred; track in the next sync-hardening ticket.
        ApplicationRecord.transaction do
          @project.project_settings
                  .where(key: %w[jira_connector_id jira_project_key
                                 linear_connector_id linear_project_id linear_project_name])
                  .destroy_all
          @project.issues.delete_all
          @project.update_column(:issues_synced_at, nil)
        end

        render json: { data: { unlinked: true } }
      end

      # POST /api/v1/projects/:id/favorite
      def favorite
        authorize! @project, to: :show?
        current_user.user_project_favorites.find_or_create_by!(project: @project)
        render json: { data: { favorited: true } }
      end

      # DELETE /api/v1/projects/:id/favorite
      def unfavorite
        authorize! @project, to: :show?
        current_user.user_project_favorites.where(project: @project).destroy_all
        render json: { data: { favorited: false } }
      end

      # GET /api/v1/projects/:id/retention_policy
      def retention_policy
        authorize! (@project.retention_policy || ProjectRetentionPolicy.new(project: @project)), to: :show?
        policy = @project.retention_policy || @project.create_retention_policy!
        render_resource(policy, ProjectRetentionPolicySerializer)
      end

      # PATCH /api/v1/projects/:id/retention_policy
      def update_retention_policy
        authorize! (@project.retention_policy || ProjectRetentionPolicy.new(project: @project)), to: :update?

        return render_resource(@project.retention_policy || @project.create_retention_policy!, ProjectRetentionPolicySerializer) if retention_policy_params.empty?

        policy = @project.retention_policy || @project.build_retention_policy
        changes_before = policy.attributes.slice(*retention_policy_params.keys)

        policy.updated_by = current_user
        if policy.update(retention_policy_params)
          AuditLogRetentionPolicyLogger.log!(
            project: @project,
            actor: current_user,
            policy: policy,
            param_keys: retention_policy_params.keys,
            changes_before: changes_before,
            request: request
          )
          render_resource(policy, ProjectRetentionPolicySerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(policy.errors)
          }, status: :unprocessable_content
        end
      end

      private

      # The org-scoped routes carry the org id (route segment or ?organization_id=), so the
      # X-Organization-ID header is optional there. Without the header, resolve the org from
      # the param through the user's memberships; with it, the two must agree. Rendering in a
      # before_action halts the chain, so the action never runs without an organization.
      def resolve_organization_from_params!
        param_org_id = params[:organization_id].to_s
        return if param_org_id.blank?

        if current_organization
          return if current_organization.id.to_s == param_org_id

          return render json: {
            error: "Organization mismatch",
            message: "X-Organization-ID does not match organization_id"
          }, status: :bad_request
        end

        org = current_user.organizations.find_by(id: param_org_id)
        return render json: { error: "Organization not found or access denied" }, status: :forbidden unless org
        return render json: { error: "Organization inactive or access denied" }, status: :forbidden unless org.is_active?

        @current_organization = org
      end

      # Action-scoped eager loading. Most actions don't need any associations preloaded
      # (favorite/unfavorite/destroy/sync_issues only touch the project row itself), so
      # the default is a bare find. Actions that read multiple settings or render the
      # full project payload opt in via PROJECT_INCLUDES_BY_ACTION.
      PROJECT_INCLUDES_BY_ACTION = {
        "show" => [ :retention_policy ],
        "settings" => [ :project_settings ],
        "update_setting" => [ :project_settings ],
        "destroy_setting" => [ :project_settings ],
        "link_jira" => [ :project_settings ],
        "link_linear" => [ :project_settings ],
        "sync_issues" => [ :project_settings ],
        "unlink_issues" => [ :project_settings ],
        "retention_policy" => [ :retention_policy ],
        "update_retention_policy" => [ :retention_policy ]
      }.freeze

      def set_project
        includes = PROJECT_INCLUDES_BY_ACTION[action_name] || []
        scope = authorized_scope(Project.all)
        scope = scope.includes(*includes) if includes.any?
        @project = scope.find(params[:id])
        reject_inactive_organization!(@project.organization) if @project.organization_id.present?
      end

      # Defense-in-depth scoping kwargs for ProjectToolEventAggregates.
      # Org projects → match events by organization_id.
      # Personal projects → match events by user_id (the owner).
      def aggregate_scope_for_project(project)
        if project.organization_id.present?
          { organization_id: project.organization_id }
        else
          { user_id: project.owner_id }
        end
      end

      # List-endpoint variant — derive kwargs for a (possibly mixed) project collection.
      # Each kwarg is added independently and the query builder ORs them together.
      def aggregate_scope_for_projects(projects)
        org_ids = projects.filter_map(&:organization_id).uniq
        has_personal_project = projects.any? { |p| p.organization_id.blank? }

        kwargs = {}
        kwargs[:organization_id] = org_ids if org_ids.any?
        kwargs[:user_id] = current_user.id if has_personal_project
        kwargs.compact
      end

      def log_project_created!
        tracked = { name: @project.name, slug: @project.slug }
        tracked[:is_personal] = true unless @project.organization_project?

        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "project.create",
          resource: @project,
          tracked_changes: tracked,
          request: request
        )

        return unless @project.organization_project?

        OrganizationAuditLog.log(
          organization: @project.organization,
          actor: current_user,
          action: "project.create",
          resource: @project,
          tracked_changes: tracked.except(:is_personal),
          request: request
        )
      end

      def log_project_deleted!
        tracked = {
          project_id: @project.id,
          name: @project.name,
          slug: @project.slug
        }

        # ProjectAuditLog rows are dependent: :destroy on the project, so user-initiated
        # deletes are recorded on the organization audit log only (durable after destroy).
        return unless @project.organization_project?

        OrganizationAuditLog.log(
          organization: @project.organization,
          actor: current_user,
          action: "project.delete",
          resource: @project,
          tracked_changes: tracked,
          request: request
        )
      end

      def project_params
        params.permit(:name, :slug, :description, :repository_url, :git_remote_url, :is_active)
      end

      def project_update_params
        params.permit(:name, :slug, :description, :repository_url, :git_remote_url, :is_active)
      end

      def retention_policy_params
        params.permit(:raw_event_ttl, :tool_events_retention, :hourly_aggregate_retention,
                      :daily_aggregate_retention, :retention_reason,
                      :cost_threshold_cents, :token_threshold, :alert_enabled)
      end
    end
  end
end
