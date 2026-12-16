# frozen_string_literal: true

module Api
  module V1
    class EventsController < BaseController
      include ToolEventFilterable

      before_action :require_organization!
      before_action :set_event, only: %i[show audit_trail attribute]

      # AIX-847: hard ceiling on rows in one export (default 25k, EXPORT_MAX_ROWS to override;
      # see ExportRowLimit). Enforced here and again in the job.
      EXPORT_HARD_CAP = ExportRowLimit.max_rows
      CONNECTOR_TOOL_NAMES = UserToolAccount::CONNECTOR_TOOL_NAMES

      # GET /api/v1/organizations/:organization_id/events
      def index
        authorize! current_organization, to: :show?
        events = authorized_scope(current_organization.tool_events)
        events = apply_filters(events)
        events = events.includes(:user, :project, :repository, :audit_logs)
        events = ToolEventSortScope.new(scope: events, params: params).call

        render_collection(events, ToolEventSerializer, serializer_params: ->(paginated) {
          { candidate_users: candidate_users_for(paginated) }.merge(project_contributor_params)
        })
      end

      # GET /api/v1/organizations/:organization_id/events/:id
      def show
        authorize! @event
        # Owner-only field gate: members keep access to their own events but never
        # receive captured prompt text. Computed once, passed to the serializer.
        show_event_text = allowed_to?(:show?, @event, with: EventTextPolicy)
        render_resource(@event, ToolEventDetailSerializer,
                        serializer_params: {
                          show_event_text: show_event_text,
                          candidate_users: candidate_users_for(@event)
                        }.merge(project_contributor_params))
      end

      # GET /api/v1/organizations/:organization_id/events/summary
      def summary
        authorize! current_organization, to: :show?

        events = authorized_scope(current_organization.tool_events)
        events = apply_time_filter(events)

        summary_data = {
          totalEvents: events.count,
          totalTokensIn: events.sum(:tokens_in),
          totalTokensOut: events.sum(:tokens_out),
          totalCostUsd: events.sum(:cost_usd).to_f,
          byTool: events.group(:tool_name).count,
          byEventType: events.group(:event_type).count,
          byUser: by_user_facet(events),
          timeRange: {
            start: events.minimum(:occurred_at)&.iso8601,
            end: events.maximum(:occurred_at)&.iso8601
          },
          exportMaxRows: EXPORT_HARD_CAP # lets the UI show the export limit (AIX-847)
        }

        render json: { data: summary_data }
      end

      # GET /api/v1/organizations/:organization_id/events/unattributed
      def unattributed
        authorize! current_organization, to: :list_unattributed?

        events = current_organization.tool_events.where(user_id: nil)
        events = apply_filters(events)

        if params[:min_confidence].present?
          events = events.where("(metadata->>'correlation_confidence')::float >= ?", params[:min_confidence].to_f)
        end

        events = events.includes(:project, :repository, :audit_logs).order(occurred_at: :desc)

        render_collection(events, ToolEventSerializer, serializer_params: ->(paginated) {
          { candidate_users: candidate_users_for(paginated) }
        })
      end

      # POST /api/v1/organizations/:organization_id/events/:id/attribute
      def attribute
        authorize! @event, to: :attribute?

        if @event.user_id.present?
          render json: { error: "Event is already attributed to a user" }, status: :unprocessable_content
          return
        end

        user = current_organization.members.find(params[:user_id])

        @event.update!(
          user_id: user.id,
          metadata: (@event.metadata || {}).merge(
            "correlation_method" => "manual",
            "correlation_confidence" => 1.0,
            "candidate_user_id" => nil
          )
        )

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "event.attribute",
          resource: @event,
          tracked_changes: { user_id: { before: nil, after: user.id } },
          request: request
        )

        render_resource(@event, ToolEventSerializer, serializer_params: { candidate_users: candidate_users_for(@event) })
      end

      # POST /api/v1/organizations/:organization_id/events/attribute_bulk
      def attribute_bulk
        authorize! current_organization, to: :attribute_bulk?

        event_ids = Array(params[:event_ids]).first(500)
        user = current_organization.members.find(params[:user_id])

        events = current_organization.tool_events.where(id: event_ids)

        if events.count != event_ids.uniq.size
          render json: { error: "One or more events not found in this organization" }, status: :unprocessable_content
          return
        end

        updated = current_organization.tool_events
          .where(id: event_ids, user_id: nil)
          .update_all([
            "user_id = ?, metadata = COALESCE(metadata, '{}'::jsonb) || ?::jsonb",
            user.id,
            '{"correlation_method":"manual","correlation_confidence":1.0}'
          ])

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "event.attribute_bulk",
          tracked_changes: { user_id: user.id, event_count: updated },
          request: request
        )

        render json: { data: { updated: updated } }
      end

      def unmapped_actors
        authorize! current_organization, to: :list_unattributed?
        render json: { data: EventsUnmappedActorsQuery.new(organization: current_organization).call }
      end

      def map_actor
        authorize! current_organization, to: :map_actor?

        membership = current_organization.organization_memberships.find_by(user_id: params[:user_id])
        if membership.nil?
          render json: { error: "User is not a member of this organization" }, status: :unprocessable_content
          return
        end

        tool_name = params[:tool_name].to_s
        identifier = params[:identifier].to_s

        unless CONNECTOR_TOOL_NAMES.include?(tool_name)
          render json: { error: "tool_name must be one of: #{CONNECTOR_TOOL_NAMES.join(', ')}" }, status: :unprocessable_content
          return
        end
        if identifier.blank?
          render json: { error: "identifier is required" }, status: :unprocessable_content
          return
        end

        account = membership.user_tool_accounts.new(tool_name: tool_name, external_user_id: identifier)
        saved = current_organization.with_lock { account.save }

        if saved
          AttributionJob.perform_async(current_organization.id)
          log_actor_mapping!(account, membership)
          render json: { data: { id: account.id, tool_name: account.tool_name, external_user_id: account.external_user_id, user_id: membership.user_id } }, status: :created
        elsif account.errors.of_kind?(:external_user_id, :already_linked)
          render json: { error: "#{tool_name} identity '#{identifier}' is already linked to another member", errors: account.errors.full_messages }, status: :unprocessable_content
        else
          render json: { error: "Unprocessable Entity", errors: account.errors.full_messages }, status: :unprocessable_content
        end
      end

      # GET /api/v1/organizations/:organization_id/events/attribution_status
      def attribution_status
        authorize! current_organization, to: :list_unattributed?
        render json: { data: AttributionRun.new(current_organization).as_json }
      end

      # POST /api/v1/organizations/:organization_id/events/run_attribution
      def run_attribution
        authorize! current_organization, to: :run_attribution?

        run = nil
        refusal = current_organization.with_lock do
          run = AttributionRun.new(current_organization)
          next :in_progress if run.in_progress?
          next :cooldown if run.cooldown_until

          run.request!
          nil
        end

        case refusal
        when :in_progress
          render json: { error: "Attribution is already running", code: "attribution_in_progress", data: run.as_json },
                 status: :conflict
        when :cooldown
          response.headers["Retry-After"] = (run.cooldown_until - Time.current).ceil.clamp(1, nil).to_s
          render json: { error: "Attribution was run moments ago", code: "attribution_cooldown", data: run.as_json },
                 status: :too_many_requests
        else
          AttributionJob.perform_async(current_organization.id)
          render json: { data: run.as_json }, status: :accepted
        end
      end

      # GET /api/v1/organizations/:organization_id/events/:id/audit_trail
      def audit_trail
        authorize! @event, to: :show?

        audit_log = @event.audit_logs.order(created_at: :desc).first

        if audit_log
          render_resource(audit_log, AuditLogSerializer)
        else
          render json: { data: nil, message: "No audit trail available for this event" }
        end
      end

      # GET /api/v1/organizations/:organization_id/events/export
      def export
        if params[:project_id].present?
          # Scope to current org so a project_id from another tenant cannot authorize here.
          @project = authorized_scope(Project.all)
            .where(organization_id: current_organization.id)
            .find(params[:project_id])
          authorize! @project, to: :export?
        else
          authorize! current_organization, to: :export_events?
        end

        events = authorized_scope(current_organization.tool_events)
        events = apply_filters(events)
        events = events.includes(:user, :project, :repository, :audit_logs)
        events = ToolEventSortScope.new(scope: events, params: params).call
        # Bounded COUNT: we only need to know whether the result exceeds the cap.
        total_count = events.limit(EXPORT_HARD_CAP + 1).count

        if total_count > EXPORT_HARD_CAP
          cap_display = ActiveSupport::NumberHelper.number_to_delimited(EXPORT_HARD_CAP)
          return render json: {
            error: "export_limit_exceeded",
            message: "Too many events (more than #{cap_display}). Narrow the date range or add filters.",
            limit: EXPORT_HARD_CAP
          }, status: :unprocessable_content
        end

        # Every export runs as a Sidekiq job in the single-threaded export capsule so
        # concurrent requests queue up instead of piling onto web workers (AIX-847).
        job_id = ToolEventExportJob.perform_async(
          export_filter_params.to_h.to_hash,
          current_user.id,
          current_organization.id,
          export_role.to_s
        )
        response.set_header(
          "Link",
          "<#{api_v1_organization_event_export_job_url(current_organization, job_id)}>; rel=\"job_status\""
        )
        render json: { job_id: job_id, message: "Export queued" }, status: :accepted
      end

      private

      # AIX-861: resolve the single project an Events view is scoped to, or
      # nil. Masking only engages for exactly one project_id (not the "none"
      # sentinel, not a multi-project filter, not org-wide) — the one case where
      # a single contributor set is unambiguous.
      def single_project_for_mask
        raw = params[:project_id]
        return nil if raw.is_a?(Array) || raw.to_s.strip.empty? || raw.to_s == "none"

        @single_project_for_mask ||= current_organization.projects.find_by(id: raw)
      end

      def project_contributor_params
        project = single_project_for_mask
        return {} if project.nil?

        { project_contributor_ids: Projects::ContributorUserIds.call(project) }
      end

      # byUser facet for the summary: { user_id => count }. When scoped to a
      # single project, non-contributor authors collapse under a single nil key
      # (Unattributed) so the facet mirrors the per-user views.
      def by_user_facet(events)
        project = single_project_for_mask
        scoped = project ? events.where(project_id: project.id) : events
        counts = scoped.where.not(user_id: nil).group(:user_id).count
        return counts if project.nil?

        contributor_ids = Projects::ContributorUserIds.call(project)
        counts.each_with_object(Hash.new(0)) do |(uid, count), memo|
          key = contributor_ids.include?(uid) ? uid : "unattributed"
          memo[key] += count
        end
      end

      def log_actor_mapping!(account, membership)
        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "events.map_actor",
          resource: account,
          tracked_changes: {
            tool_name: account.tool_name,
            external_user_id: account.external_user_id,
            user_id: membership.user_id
          },
          request: request
        )
      end

      def candidate_users_for(events_or_event)
        events = Array(events_or_event)
        ids = events.filter_map { |e| e.metadata&.dig("candidate_user_id") }.uniq
        ids.any? ? current_organization.members.where(id: ids).index_by { |u| u.id.to_s } : {}
      end

      # Loaded org-wide on purpose (keeps 403 vs 404 behaviour); per-event visibility
      # (OO/SA all, PO owned projects + own, PM own) is enforced by ToolEventPolicy#show?.
      def set_event
        @event = current_organization.tool_events
                                     .includes(:user, :project, :repository, :audit_logs, :event_text)
                                     .find(params[:id])
      end

      # Delegates to ToolEventFilterable using request params hash
      def apply_filters(scope)
        apply_tool_event_filters(scope, params.to_unsafe_h)
      end

      def apply_time_filter(scope)
        apply_tool_event_time_filter(scope, params.to_unsafe_h)
      end

      def export_role
        if current_user.global_admin?
          :global_admin
        elsif current_user.admin_of?(current_organization)
          :org_admin
        elsif @project && allowed_to?(:export?, @project)
          :org_admin
        else
          :member
        end
      end

      def export_filter_params
        params.permit(:tool_name, :user_id, :project_id, :repository_id,
                      :model, :start_date, :end_date, :risk_level,
                      :sort_by, :direction, :tz, :search,
                      :event_type, event_type: [], repository_id: [])
      end
    end
  end
end
