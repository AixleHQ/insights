# frozen_string_literal: true

module Api
  module V1
    class ProjectConnectorsController < BaseController
      before_action :set_project
      before_action :set_connector, only: %i[show update destroy test sync]

      # GET /api/v1/projects/:project_id/connectors
      def index
        authorize! @project, to: :show?, with: ProjectPolicy
        connectors = @project.project_connectors.order(:connector_type)
        connectors = connectors.by_type(params[:type]) if params[:type].present?
        connectors = connectors.active if params[:active] == "true"
        render_collection(connectors, ProjectConnectorSerializer)
      end

      # GET /api/v1/projects/:project_id/connectors/:id
      def show
        authorize! @connector
        render_resource(@connector, ProjectConnectorSerializer)
      end

      # POST /api/v1/projects/:project_id/connectors
      def create
        # Build minimal unsaved connector just for the policy check so authorize!
        # fires before any information-disclosing early returns.
        @connector = @project.project_connectors.new(connector_type: params[:connector_type])
        authorize! @connector

        multi_instance = ProjectConnector::MULTI_INSTANCE_CONNECTOR_TYPES.include?(params[:connector_type].to_s)

        if multi_instance
          @connector.assign_attributes(connector_params)
        else
          existing = @project.project_connectors.find_by(connector_type: params[:connector_type])
          if existing&.is_active?
            return render json: {
              error: "Unprocessable Entity",
              errors: { connector_type: [ "already exists for this project" ] }
            }, status: :unprocessable_content
          end
          # Reuse existing record for retry-on-error UX, or keep the new one
          @connector = existing || @connector
          @connector.assign_attributes(connector_params)
        end

        # Validate API key / webhook URL for AI providers and Slack webhooks
        provider = Oauth::BaseProvider.for(@connector) if @connector.ai_provider? || @connector.slack_webhook?
        result = provider&.test_connection || { success: true }

        unless result[:success]
          error_msg = result[:error] || "Invalid API key"
          # A failed first attempt leaves no row behind; only an existing row being retried keeps the error.
          if @connector.persisted?
            @connector.assign_attributes(is_active: false, status: "error", last_error: error_msg)
            unless @connector.save
              Rails.logger.warn("[ProjectConnector] Failed to persist error state for " \
                                "#{@connector.connector_type}: #{@connector.errors.full_messages}")
            end
          end
          return render json: {
            error: "Unprocessable Entity",
            errors: { access_token: [ error_msg ] }
          }, status: :unprocessable_content
        end

        # AI connectors start a usage backfill right away; a blank last_sync_at makes that first
        # run cover the provider's full initial window instead of the 7-day recurring one.
        if @connector.usage_syncable?
          @connector.assign_attributes(is_active: true, status: "testing", last_error: nil, last_sync_at: nil)
        else
          @connector.assign_attributes(is_active: true, status: "connected", last_error: nil, last_sync_at: Time.current)
        end
        if @connector.save
          enqueue_usage_sync(@connector)
          ProjectAuditLog.log(
            project: @project,
            actor: current_user,
            action: "connector.create",
            resource: @connector,
            tracked_changes: { connector_type: @connector.connector_type },
            request: request
          )
          render_created(@connector, ProjectConnectorSerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@connector.errors)
          }, status: :unprocessable_content
        end
      end

      # PATCH /api/v1/projects/:project_id/connectors/:id
      def update
        authorize! @connector

        # Track only non-sensitive fields; token fields are intentionally excluded from audit logs.
        changes_before = @connector.slice(:is_active, :status, :external_org_name, :label)

        if @connector.update(connector_update_params)
          changes_after = @connector.slice(:is_active, :status, :external_org_name, :label)
          ProjectAuditLog.log(
            project: @project,
            actor: current_user,
            action: "connector.update",
            resource: @connector,
            tracked_changes: { before: changes_before, after: changes_after },
            request: request
          )
          render_resource(@connector, ProjectConnectorSerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@connector.errors)
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/projects/:project_id/connectors/:id
      def destroy
        authorize! @connector

        connector_type = @connector.connector_type
        @connector.destroy!

        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "connector.delete",
          resource: @connector,
          tracked_changes: { connector_type: connector_type },
          request: request
        )

        render_no_content
      end

      # POST /api/v1/projects/:project_id/connectors/:id/test
      # Supports all connector types via Oauth::BaseProvider.for dispatch,
      # including AI providers (Anthropic, OpenAI, etc.) and Slack webhooks.
      def test
        authorize! @connector, to: :test?

        # Mark testing immediately so concurrent readers see the in-progress state.
        # Note: if this process is killed before the provider call completes, the
        # connector will remain in "testing". A background cleanup job or Temporal
        # workflow should reset connectors stuck in this state beyond a timeout.
        @connector.mark_testing!
        provider = Oauth::BaseProvider.for(@connector)
        result = provider.test_connection

        if result[:success]
          @connector.mark_connected!
          ProjectAuditLog.log(
            project: @project,
            actor: current_user,
            action: "connector.test",
            resource: @connector,
            tracked_changes: { connector_type: @connector.connector_type, success: true },
            request: request
          )
          render json: { data: { success: true, message: "Connection successful" } }
        else
          @connector.mark_error!(result[:error])
          ProjectAuditLog.log(
            project: @project,
            actor: current_user,
            action: "connector.test",
            resource: @connector,
            tracked_changes: { connector_type: @connector.connector_type, success: false, error: result[:error] },
            request: request
          )
          render json: { data: { success: false, error: result[:error] } }, status: :ok
        end
      rescue ActionPolicy::Unauthorized
        raise
      rescue StandardError => e
        @connector.mark_error!(e.message)
        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "connector.test",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type, success: false, error: e.message },
          request: request
        )
        render json: { data: { success: false, error: e.message } }, status: :ok
      end

      # POST /api/v1/projects/:project_id/connectors/:id/sync
      def sync
        authorize! @connector, to: :sync?
        start_sync(@connector)
        enqueue_usage_sync(@connector)
        ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "connector.sync",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type },
          request: request
        )
        render_resource(@connector, ProjectConnectorSerializer)
      end

      # POST /api/v1/projects/:project_id/connectors/sync_all
      def sync_all
        # Same gate as member #sync (ProjectConnectorPolicy#sync?) — not ProjectPolicy#update?,
        # so global admins who are project members stay consistent across both entry points.
        authorize! ProjectConnector.new(project: @project), to: :sync?
        # `.active` excludes disconnected; `is_active: true` excludes soft-disabled rows.
        # `testing` is skipped: that connector already has a sync in flight, so re-enqueueing
        # would duplicate the job. Errored connectors are included: the usage sync re-checks
        # the key against the provider, so they only return to connected if it accepts it.
        # Records are loaded once, before start_sync flips them to `testing`.
        connectors = @project.project_connectors
                              .active
                              .where(is_active: true)
                              .where.not(status: "testing")
                              .order(:created_at)
                              .to_a
        ProjectConnector.transaction do
          connectors.each do |connector|
            start_sync(connector)
            ProjectAuditLog.log(
              project: @project,
              actor: current_user,
              action: "connector.sync",
              resource: connector,
              tracked_changes: { connector_type: connector.connector_type },
              request: request
            )
          end
        end
        # Enqueue after commit so the job never races the `testing` status write.
        connectors.each { |connector| enqueue_usage_sync(connector) }
        # Render by id: the status filter above would drop rows that start_sync just set to testing.
        synced = @project.project_connectors.where(id: connectors.map(&:id)).order(:created_at)
        render_collection(synced, ProjectConnectorSerializer)
      end

      # GET /api/v1/projects/:project_id/connectors/otel_status
      # Project-scoped boolean: is an OTLP connector connected in the org? Lets members see the
      # setup entry point without access to the owner-only org connector list. Exposes no
      # token or connector details; the token endpoint below keeps its own role gate.
      def otel_status
        authorize! @project, to: :show?, with: ProjectPolicy

        connected = @project.organization&.organization_connectors&.by_type("otel")&.exists?(status: "connected") || false
        response.headers["Cache-Control"] = "no-store"
        render json: { data: { connected: connected } }
      end

      # GET /api/v1/projects/:project_id/connectors/otel_ingest_token
      # Copy the org OTLP ingest token from the project-level setup instructions. Gated by
      # project role: owners and members may read it, viewers may not (AIX-864). The token
      # is an org-wide secret, so every read is audit-logged and never cached.
      def otel_ingest_token
        authorize! @project, to: :reveal_otel_token?, with: ProjectPolicy

        connector = @project.organization&.organization_connectors&.by_type("otel")&.first
        result = Connectors::IngestTokenReveal.call(connector)
        unless result.success?
          return render json: {
            error: "Not Found",
            code: "token_not_retrievable",
            message: otel_token_unavailable_message(result.error)
          }, status: :not_found
        end

        # Reading a secret must leave a trace; log against the project the request came through.
        audit_entry = ProjectAuditLog.log(
          project: @project,
          actor: current_user,
          action: "connector.reveal_token",
          resource: connector,
          tracked_changes: { connector_type: connector.connector_type },
          request: request
        )
        if audit_entry.nil?
          return render json: {
            error: "Service Unavailable",
            message: "Could not record this action. Try again."
          }, status: :service_unavailable
        end

        response.headers["Cache-Control"] = "no-store"
        render json: { data: { ingestToken: result.token } }
      end

      private

      # AI provider connectors go to `testing` until AiUsageSyncJob pulls their usage and marks
      # them connected or errored (AIX-885). Anything else (Slack, or a project without an
      # organization to own the events) has nothing to pull, so it is marked synced directly.
      def start_sync(connector)
        connector.usage_syncable? ? connector.mark_testing! : connector.mark_synced!
      end

      def enqueue_usage_sync(connector)
        return unless connector.usage_syncable?

        AiUsageSyncJob.perform_async(connector.organization_id, connector.connector_type, connector.id)
      end

      def otel_token_unavailable_message(error)
        case error
        when :token_not_retrievable
          "This token cannot be read back. Regenerate it to get a new one."
        else
          "No OTLP ingest token is configured for this organization."
        end
      end

      def set_project
        @project = authorized_scope(Project.all).find(params[:project_id])
        reject_inactive_organization!(@project.organization) if @project.organization_id.present?
      end

      def set_connector
        @connector = @project.project_connectors.find(params[:id])
      end

      def connector_params
        params.permit(:connector_type, :access_token, :refresh_token, :token_expires_at,
                      :external_org_id, :external_org_name, :is_active, :label)
      end

      def connector_update_params
        params.permit(:access_token, :refresh_token, :token_expires_at,
                      :external_org_id, :external_org_name, :is_active, :label)
      end
    end
  end
end
