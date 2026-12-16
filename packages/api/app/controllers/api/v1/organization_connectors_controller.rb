# frozen_string_literal: true

module Api
  module V1
    class OrganizationConnectorsController < BaseController
      # Push-based connectors: clients send data to us, nothing is polled or probed,
      # so sync and test actions don't apply.
      NO_SYNC_CONNECTOR_TYPES = %w[otel].freeze

      before_action :require_organization!
      before_action :set_connector,
                    only: %i[show update destroy test sync regenerate_token ingest_token
                             available_repos available_projects sync_status
                             send_test inbox_status disable enable]
      before_action :reject_aixle_flow_connector!,
                    only: %i[update test sync regenerate_token ingest_token available_repos
                             available_projects send_test inbox_status enable]

      # GET /api/v1/organizations/:organization_id/connectors
      def index
        connectors = connectors_visible_until_flow_139.order(:connector_type)
        authorize! connectors.new

        # Allow filtering by type
        connectors = connectors.by_type(params[:type]) if params[:type].present?
        connectors = connectors.active if params[:active] == "true"

        render_collection(
          connectors, OrganizationConnectorSerializer,
          serializer_params: connector_serializer_params(collection: true, flow_deployments: flow_deployments_for(connectors))
        )
      end

      # GET /api/v1/organizations/:organization_id/connectors/:id
      def show
        authorize! @connector
        render_resource(@connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
      end

      # POST /api/v1/organizations/:organization_id/connectors
      def create
        @connector = current_organization.organization_connectors.new(connector_params)
        authorize! @connector
        return render_aixle_flow_not_supported if @connector.aixle_flow?

        if @connector.ai_provider? || @connector.slack_webhook? || @connector.cursor? || @connector.bedrock?
          provider = Oauth::BaseProvider.for(@connector)
          result = provider.test_connection
          unless result[:success]
            error_key = @connector.bedrock? ? :config : :access_token
            return render json: {
              error: "Unprocessable Entity",
              errors: { error_key => [ result[:error] || "Invalid API key" ] }
            }, status: :unprocessable_content
          end
        end

        # Email-invoice inboxes have no credential to verify — they are ready to
        # receive the moment the address exists. Assign the operator-chosen prefix
        # (if any) before save so the token/address is generated on create.
        if @connector.email_invoice?
          @connector.status = "connected"
          if (prefix = normalize_local_part(inbox_prefix_param)).present?
            @connector.config = (@connector.config || {}).merge("inbox_local_part" => prefix)
          end
        end

        if @connector.save
          # Email inboxes: immediately verify the receive chain end-to-end with a
          # synthetic message so the UI can show a green system check on create.
          deliver_self_test!(@connector) if @connector.email_invoice?

          OrganizationAuditLog.log(
            organization: current_organization,
            actor: current_user,
            action: "connector.create",
            resource: @connector,
            tracked_changes: { connector_type: @connector.connector_type },
            request: request
          )
          render_connector_with_token(@connector, status: :created)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@connector.errors)
          }, status: :unprocessable_content
        end
      end

      def regenerate_token
        return regenerate_inbox_token if @connector.email_invoice?

        authorize! @connector, to: :update?

        unless @connector.token_bearing?
          return render json: {
            error: "Unprocessable Entity",
            errors: { connector_type: [ "does not use an ingest token" ] }
          }, status: :unprocessable_content
        end

        @connector.rotate_ingest_token!

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.regenerate_token",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type },
          request: request
        )

        render_connector_with_token(@connector)
      end

      # GET /api/v1/organizations/:organization_id/connectors/:id/ingest_token
      def ingest_token
        authorize! @connector, to: :reveal_token?

        result = Connectors::IngestTokenReveal.call(@connector)
        unless result.success?
          return render_ingest_token_error(result.error)
        end

        # Reading a secret must leave a trace; OrganizationAuditLog.log swallows its own
        # failures, so refuse to hand the token out when no entry was written.
        audit_entry = OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.reveal_token",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type },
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

      # PATCH /api/v1/organizations/:organization_id/connectors/:id
      def update
        authorize! @connector

        changes_before = @connector.slice(:is_active, :status, :external_account_name)

        attrs = connector_update_params.to_h.stringify_keys

        if (incoming_config = attrs.delete("config")).present?
          attrs["config"] = merge_connector_config(incoming_config) if config_editable?
        end

        @connector.assign_attributes(attrs)

        run_test_connection = (params[:access_token].present? && (@connector.ai_provider? || @connector.slack_webhook? || @connector.cursor?)) ||
                               (@connector.bedrock? && incoming_config.present?)

        if run_test_connection
          provider = Oauth::BaseProvider.for(@connector)
          result = provider.test_connection
          unless result[:success]
            error_key = @connector.bedrock? ? :config : :access_token
            return render json: {
              error: "Unprocessable Entity",
              errors: { error_key => [ result[:error] || "Invalid API key" ] }
            }, status: :unprocessable_content
          end
        end

        if @connector.save
          OrganizationAuditLog.log(
            organization: current_organization,
            actor: current_user,
            action: "connector.update",
            resource: @connector,
            tracked_changes: { before: changes_before, after: @connector.slice(:is_active, :status, :external_account_name) },
            request: request
          )
          render_resource(@connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@connector.errors)
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/organizations/:organization_id/connectors/:id
      def destroy
        authorize! @connector
        return revoke_aixle_flow_connector if @connector.aixle_flow?

        connector_type = @connector.connector_type
        @connector.destroy!

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.delete",
          resource: @connector,
          tracked_changes: { connector_type: connector_type },
          request: request
        )

        render_no_content
      rescue ActiveRecord::RecordNotDestroyed => e
        render json: {
          error: "Unprocessable Entity",
          errors: { base: [ e.message ] }
        }, status: :unprocessable_content
      end

      # POST /api/v1/organizations/:organization_id/connectors/:id/test
      def test
        authorize! @connector, to: :test?
        return render_sync_not_supported if sync_not_supported?

        # Mark testing immediately so concurrent readers see the in-progress state.
        # Note: if this process is killed before the provider call completes, the
        # connector will remain in "testing". A background cleanup job or Temporal
        # workflow should reset connectors stuck in this state beyond a timeout.
        @connector.mark_testing!
        provider = Oauth::BaseProvider.for(@connector)
        result = provider.test_connection

        if result[:success]
          @connector.mark_connected!
          OrganizationAuditLog.log(
            organization: current_organization,
            actor: current_user,
            action: "connector.test",
            resource: @connector,
            tracked_changes: { connector_type: @connector.connector_type, success: true },
            request: request
          )
          render json: { data: { success: true, message: "Connection successful" } }
        else
          @connector.mark_error!(result[:error])
          OrganizationAuditLog.log(
            organization: current_organization,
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
        render json: { data: { success: false, error: e.message } }, status: :ok
      end

      # GET /api/v1/organizations/:organization_id/connectors/:id/available_repos
      def available_repos
        authorize! @connector, to: :available_repos?

        provider = Oauth::BaseProvider.for(@connector)
        repos = provider.fetch_repositories(
          page: params.fetch(:page, 1).to_i,
          per_page: params.fetch(:per_page, 50).to_i
        )

        linked_ids = @connector.repositories.linked.pluck(:external_id).to_set
        repos = repos.map do |r|
          r.merge(already_linked: linked_ids.include?(r[:external_id]))
           .transform_keys { |k| k.to_s.camelize(:lower) }
        end

        render json: { data: repos }
      rescue ActionPolicy::Unauthorized
        raise
      rescue StandardError => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      # GET /api/v1/organizations/:organization_id/connectors/:id/available_projects
      def available_projects
        authorize! @connector, to: :available_projects?

        provider = Oauth::BaseProvider.for(@connector)
        projects = provider.fetch_projects.map do |p|
          p.transform_keys { |k| k.to_s.camelize(:lower) }
        end
        render json: { data: projects }
      rescue ActionPolicy::Unauthorized
        raise
      rescue StandardError => e
        render json: { error: e.message }, status: :unprocessable_content
      end

      # POST /api/v1/organizations/:organization_id/connectors/:id/sync
      def sync
        authorize! @connector, to: :sync?
        return render_sync_not_supported if sync_not_supported?
        return render_sync_inactive unless @connector.is_active?

        @connector.mark_testing!
        ConnectorSyncService.enqueue(@connector)
        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.sync",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type },
          request: request
        )
        render_resource(@connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
      end

      # GET /api/v1/organizations/:organization_id/connectors/:id/sync_status
      def sync_status
        authorize! @connector, to: :sync_status?

        render json: {
          connector_type: @connector.connector_type,
          status:         @connector.status,
          last_sync_at:   @connector.last_sync_at&.iso8601,
          last_error:     @connector.last_error,
          total_events:   @connector.synced_event_count,
          repository_count: @connector.repositories.count,
          last_event_at:  @connector.synced_event_last_occurred_at&.iso8601
        }
      end

      # GET /api/v1/organizations/:organization_id/connectors/health
      def health
        authorize! current_organization.organization_connectors.new, to: :health?

        active_connectors = connectors_visible_until_flow_139.active.order(:connector_type)
        active_connectors.select { |c| c.status == "connected" }.each do |connector|
          ConnectorConnectionProbe.call(connector)
        end

        all_connectors    = connectors_visible_until_flow_139
        active_connectors = all_connectors.active.order(:connector_type).to_a
        status_counts     = all_connectors.group(:status).count
        snapshot_stats    = ConnectorHealthSnapshot.stats_for_org(current_organization.id, since: 7.days.ago)

        stale_ids = active_connectors.select(&:stale?).map(&:id).to_set
        stuck_ids = active_connectors.select(&:stuck?).map(&:id).to_set

        # stale/stuck/healthy are derived overlays on the status counts, not a partition:
        # stale ⊆ connected, stuck ⊆ testing. They do not sum to total.
        summary = {
          total:        status_counts.values.sum,
          connected:    status_counts.fetch("connected", 0),
          testing:      status_counts.fetch("testing", 0),
          error:        status_counts.fetch("error", 0),
          disconnected: status_counts.fetch("disconnected", 0),
          stale:        stale_ids.size,
          stuck:        stuck_ids.size,
          healthy:      active_connectors.count(&:healthy?)
        }

        connectors_data = active_connectors.map do |c|
          st    = snapshot_stats[c.id] || {}
          total = st[:success_count].to_i + st[:failure_count].to_i
          {
            id:                      c.id,
            connector_type:          c.connector_type,
            status:                  c.status,
            last_sync_at:            c.last_sync_at&.iso8601,
            last_error:              c.last_error,
            stale:                   stale_ids.include?(c.id),
            stuck:                   stuck_ids.include?(c.id),
            success_rate_7d:         total > 0 ? (st[:success_count].to_f / total).round(4) : nil,
            avg_sync_duration_ms_7d: st[:avg_duration_ms]&.round(1)
          }
        end

        render json: { data: { summary:, connectors: connectors_data } }
      end

      # GET /api/v1/organizations/:organization_id/connectors/authorize/:type
      def authorize_url
        authorize! current_organization.organization_connectors.new(connector_type: params[:type]), to: :authorize?

        provider_class = Oauth::BaseProvider.provider_class(params[:type])
        auth_url = provider_class.authorization_url(
          organization_id: current_organization.id,
          redirect_uri: oauth_callback_url
        )

        render json: { data: { authorize_url: auth_url } }
      rescue Oauth::MissingCredentialsError => e
        render json: { error: e.message, code: "integration_not_configured" }, status: :service_unavailable
      end

      # POST /api/v1/organizations/:organization_id/connectors/callback
      def callback
        connector_type = params[:connector_type]
        code = params[:code]

        authorize! current_organization.organization_connectors.new(connector_type: connector_type), to: :callback?

        provider_class = Oauth::BaseProvider.provider_class(connector_type)
        token_data = provider_class.exchange_code(code, redirect_uri: oauth_callback_url)

        external_org_id = token_data[:account_id]
        multi_instance = OrganizationConnector::MULTI_INSTANCE_CONNECTOR_TYPES.include?(connector_type)
        if multi_instance && external_org_id.blank?
          return render json: {
            error: "Unprocessable Entity",
            errors: { external_org_id: [ "is required for this connector type" ] }
          }, status: :unprocessable_content
        end

        connector = if multi_instance
          current_organization.organization_connectors
                              .find_or_initialize_by(connector_type: connector_type, external_org_id: external_org_id)
        else
          current_organization.organization_connectors
                              .find_or_initialize_by(connector_type: connector_type)
        end
        creating = connector.new_record?
        connector.assign_attributes(
          access_token: token_data[:access_token],
          refresh_token: token_data[:refresh_token],
          token_expires_at: token_data[:expires_at],
          external_org_id: external_org_id,
          external_org_name: token_data[:account_name],
          is_active: true,
          status: "connected",
          last_error: nil
        )
        connector.label = params[:label] if params[:label].present?

        if connector.save
          OrganizationAuditLog.log(
            organization: current_organization,
            actor: current_user,
            action: creating ? "connector.create" : "connector.update",
            resource: connector,
            tracked_changes: { connector_type: connector.connector_type, via: "oauth_callback" },
            request: request
          )
          if creating
            connector.mark_testing!
            ConnectorSyncService.enqueue(connector)
          end
          render_resource(connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(connector.errors)
          }, status: :unprocessable_content
        end
      rescue ActiveRecord::RecordNotUnique
        # Two simultaneous OAuth callbacks for the same org + external_org_id raced on
        # idx_org_connectors_oauth_dedup. The other request already inserted the row —
        # return it as if this callback succeeded (idempotent reconnect).
        # The winning request already called mark_testing! and enqueued the sync — no re-enqueue needed.
        connector = current_organization.organization_connectors
                                        .find_by!(connector_type: connector_type, external_org_id: external_org_id)
        render_resource(connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
      rescue Oauth::MissingCredentialsError => e
        render json: { error: e.message, code: "integration_not_configured" }, status: :service_unavailable
      end

      # POST /api/v1/organizations/:organization_id/connectors/:id/send_test
      # Verifies the full receive chain without external mail: builds a synthetic
      # inbound message addressed to this inbox and runs it through InvoicesMailbox.
      def send_test
        authorize! @connector, to: :send_test?

        unless @connector.email_invoice?
          return render json: { error: "Not an email-invoice connector" }, status: :unprocessable_content
        end

        return if send_test_rate_limited?

        invoice = deliver_self_test!(@connector)
        created = invoice.present?

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.send_test",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type, delivered: created },
          request: request
        )

        if created
          render json: { data: { success: true, message: "Test email received", invoice_id: invoice.id } }
        else
          render json: { data: { success: false, error: "Test email was not received (check inbox status)" } }, status: :ok
        end
      end

      # GET /api/v1/organizations/:organization_id/connectors/:id/inbox_status
      # Lightweight polling endpoint for the setup flow: reports whether the
      # synthetic self-test passed and whether any real forwarded invoice has
      # arrived yet (so the UI can confirm the address was copied correctly).
      def inbox_status
        authorize! @connector, to: :show?

        unless @connector.email_invoice?
          return render json: { error: "Not an email-invoice connector" }, status: :unprocessable_content
        end

        inbound = @connector.provider_invoices.inbound.received
        last_inbound = inbound.order(:received_at).last

        render json: { data: {
          self_test_passed: @connector.provider_invoices.self_test.exists?,
          inbound_received_count: inbound.count,
          last_inbound_received_at: last_inbound&.received_at&.iso8601
        } }
      end

      # POST /api/v1/organizations/:organization_id/connectors/:id/regenerate_token
      # Rotates the inbox token, invalidating the previous forwarding address.
      # Dispatched from #regenerate_token for email_invoice connectors.
      def regenerate_inbox_token
        authorize! @connector, to: :regenerate_token?

        @connector.update!(webhook_token: OrganizationConnector.generate_unique_inbox_token)
        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.regenerate_token",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type },
          request: request
        )
        render_resource(@connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
      end

      # POST /api/v1/organizations/:organization_id/connectors/:id/disable
      # Soft-disable: stops accepting mail (scope :active excludes it) but keeps the
      # inbox token, address, and invoice history intact so it can be re-enabled.
      def disable
        authorize! @connector, to: :disable?
        return revoke_aixle_flow_connector(render_connector: true) if @connector.aixle_flow?

        @connector.mark_disconnected!
        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.disable",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type },
          request: request
        )
        render_resource(@connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
      end

      # POST /api/v1/organizations/:organization_id/connectors/:id/enable
      # Re-enables a soft-disabled connector, keeping the same forwarding address.
      def enable
        authorize! @connector, to: :enable?

        @connector.reactivate!
        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "connector.enable",
          resource: @connector,
          tracked_changes: { connector_type: @connector.connector_type },
          request: request
        )
        render_resource(@connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params)
      end

      private

      # Maps an IngestTokenReveal failure code onto the organization endpoint's response shape:
      # a non-token-bearing connector is a client error (422), a write-only token is a 404.
      def render_ingest_token_error(error)
        if error == :not_token_bearing
          render json: {
            error: "Unprocessable Entity",
            errors: { connector_type: [ "does not use an ingest token" ] }
          }, status: :unprocessable_content
        else
          render json: {
            error: "Not Found",
            code: "token_not_retrievable",
            message: "This token cannot be read back. Regenerate it to get a new one."
          }, status: :not_found
        end
      end

      # Rejected-ingest details and the secret inbox address are owner/admin-only;
      # members can still list connectors and see non-sensitive metadata.
      # One query for every aixle_flow connector on the list; none when there is no such connector.
      def flow_deployments_for(connectors)
        ids = connectors.by_type("aixle_flow").reorder(nil).distinct.pluck(Arel.sql("config ->> 'flow_deployment_id'")).compact
        return {} if ids.empty?

        FlowDeployment.where(id: ids).index_by(&:id)
      end

      def connector_serializer_params(extra = {})
        org = current_organization
        owner = org && (current_user&.role_in(org) == "owner" || current_user&.global_admin?)
        extra.merge(show_rejection: owner ? true : false, can_manage: owner ? true : false)
      end

      def render_connector_with_token(connector, status: :ok)
        data = OrganizationConnectorSerializer.new(connector, params: connector_serializer_params).serialize
        data[:ingestToken] = connector.plaintext_token if connector.plaintext_token

        render json: { data: data }, status: status
      end

      def sync_not_supported?
        NO_SYNC_CONNECTOR_TYPES.include?(@connector.connector_type)
      end

      def render_sync_not_supported
        render json: {
          error: "Unprocessable Entity",
          errors: { base: [ "This connector type does not support sync or test" ] }
        }, status: :unprocessable_content
      end

      # Each self-test stores an encrypted, 7-year-retention S3 object plus a
      # self_test invoice row, so the endpoint must be throttled. Cap per connector
      # per minute (same cache-increment pattern as IngestRateLimiter). Renders a 429
      # and returns true when the caller is over budget.
      SEND_TEST_LIMIT_PER_MINUTE = 5

      def send_test_rate_limited?
        window = Time.current.to_i / 60
        key = "send_test:rate:#{@connector.id}:#{window}"
        count = Rails.cache.increment(key, 1, expires_in: 70.seconds)

        return false if count.nil? || count <= SEND_TEST_LIMIT_PER_MINUTE

        render json: { error: "Rate Limited", code: "rate_limit_exceeded", retry_after: 60 },
               status: :too_many_requests
        true
      end

      # Syncing an inactive connector would mark it `testing` while the sync job skips it
      # (it only processes active connectors), wedging the UI on "Syncing" (AIX-793).
      def render_sync_inactive
        render json: {
          error: "Unprocessable Entity",
          errors: { base: [ "This connector is inactive. Reconnect it before syncing." ] }
        }, status: :unprocessable_content
      end

      def set_connector
        @connector = connectors_visible_until_flow_139.find(params[:id])
      end

      def connectors_visible_until_flow_139
        connectors = current_organization.organization_connectors
        others = connectors.where.not(connector_type: "aixle_flow")
        return others unless aixle_flow_visible?

        others.or(connectors.where(connector_type: "aixle_flow").where.not(status: "disconnected"))
      end

      def aixle_flow_visible?
        current_user.global_admin? || current_user.role_in(current_organization) == "owner"
      end

      def reject_aixle_flow_connector!
        render_aixle_flow_not_supported if @connector.aixle_flow?
      end

      def render_aixle_flow_not_supported
        render json: {
          error: "Unprocessable Entity",
          errors: { base: [ "This action does not apply to an Aixle Flow connection" ] }
        }, status: :unprocessable_content
      end

      def revoke_aixle_flow_connector(render_connector: false)
        @connector.disconnect_aixle_flow!

        OrganizationAuditLog.log(
          organization: current_organization,
          actor: current_user,
          action: "aixle_flow_revoked_by_owner",
          resource: @connector,
          tracked_changes: { flow_company_id: @connector.config["flow_company_id"] },
          request: request
        )

        return render_resource(@connector, OrganizationConnectorSerializer, serializer_params: connector_serializer_params) if render_connector

        render_no_content
      end

      # Routes a synthetic self-test message through the real InvoicesMailbox path
      # and returns the resulting self_test ProviderInvoice (or nil if not created /
      # the pipeline failed). Never raises: the self-test is a best-effort receive-chain
      # check layered on top of an already-committed connector, so an S3/mail outage
      # must report "not delivered", not 500 the create/send_test request.
      def deliver_self_test!(connector)
        inbound = build_synthetic_inbound(connector)
        ApplicationMailbox.route(inbound)
        connector.provider_invoices.self_test.order(:created_at).last
      rescue StandardError => e
        Rails.logger.warn("[connectors] self-test delivery failed for #{connector.id}: #{e.message}")
        nil
      end

      # Builds and persists a synthetic inbound email addressed to this connector's
      # inbox, so send_test exercises the real InvoicesMailbox routing + persistence
      # path without any external mail provider.
      def build_synthetic_inbound(connector)
        raw = <<~EML
          From: billing-test@anthropic.com
          To: #{connector.inbox_address}
          Subject: [TEST] Aixle Insights invoice inbox verification
          Message-ID: <test-#{SecureRandom.uuid}@db90>
          Date: #{Time.current.rfc2822}
          X-DB90-Source: #{InvoicesMailbox.self_test_marker}
          Content-Type: text/plain; charset=UTF-8

          This is a synthetic test message confirming the invoice inbox is wired up.
        EML
        ActionMailbox::InboundEmail.create_and_extract_message_id!(raw)
      end

      # Safely read the operator-chosen inbox prefix. params[:config] may arrive as a
      # string (not a hash) from a malformed client; guard so that never raises a
      # TypeError -> 500. Returns nil when absent or the wrong shape.
      def inbox_prefix_param
        config = params[:config]
        return nil unless config.is_a?(ActionController::Parameters) || config.is_a?(Hash)

        config[:inbox_local_part]
      end

      # Normalizes the operator prefix to a safe, RFC-valid local-part fragment.
      # Capped at MAX_INBOX_PREFIX_LENGTH so the full local part (invoices + prefix +
      # 48-char token) stays within RFC 5321's 64-char limit — a longer prefix would
      # produce an address many MTAs silently reject, so mail would never arrive.
      MAX_INBOX_PREFIX_LENGTH = 6

      def normalize_local_part(value)
        slug = value.to_s.downcase.gsub(/[^a-z0-9]+/, "-").delete_prefix("-").delete_suffix("-")
        slug[0, MAX_INBOX_PREFIX_LENGTH].to_s.delete_suffix("-").presence
      end

      def connector_params
        params.permit(:connector_type, :access_token, :refresh_token, :token_expires_at,
                      :external_account_id, :external_account_name, :webhook_secret, :is_active, :label,
                      config: [ :log_group_name, :region ])
      end

      def connector_update_params
        params.permit(:access_token, :refresh_token, :token_expires_at,
                      :external_account_id, :external_account_name, :webhook_secret, :is_active, :label,
                      config: [ :sync_repositories, :sync_pull_requests, :inbox_local_part,
                               :log_group_name, :region, :price_per_seat_usd, :seat_price_period ])
      end

      # Config is operator-editable for source-control sync toggles, Bedrock log settings,
      # the Anthropic seat price (claude.ai subscription rate has no API source — see
      # SeatAdapter), and the email-invoice inbox prefix.
      def config_editable?
        @connector.source_control? || @connector.bedrock? ||
          @connector.connector_type == "anthropic" || @connector.email_invoice?
      end

      def merge_connector_config(incoming_config)
        existing = (@connector.config || {}).stringify_keys
        to_set = incoming_config.reject { |_, v| v.nil? }
        # The inbox prefix becomes part of the forwarding address, so it must be
        # normalized and length-capped here too (not only on create) — otherwise an
        # update could set an RFC-invalid local part that silently breaks delivery.
        if to_set.key?("inbox_local_part")
          normalized = normalize_local_part(to_set["inbox_local_part"])
          to_set = to_set.except("inbox_local_part")
          to_set["inbox_local_part"] = normalized if normalized.present?
        end
        to_delete = incoming_config.select { |_, v| v.nil? }.keys
        existing.merge(to_set).except(*to_delete)
      end

      def oauth_callback_url
        # Redirect to frontend callback page which handles the OAuth popup flow
        frontend_url = ENV.fetch("FRONTEND_URL", "http://localhost:5173")
        "#{frontend_url}/integrations/callback"
      end
    end
  end
end
