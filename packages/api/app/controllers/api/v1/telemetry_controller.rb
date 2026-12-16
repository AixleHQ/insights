# frozen_string_literal: true

module Api
  module V1
    class TelemetryController < BaseController
      # Ingest from the user's MCP tool, not the dashboard: it keeps its own volume (FLOW-356).
      skip_before_action :throttle_user_requests!
      # `user_id` is deliberately absent (FR-22): events are stored under the authenticated user.
      PERMITTED_EVENT_FIELDS = %i[
        tool_name event_type model tokens_in tokens_out cost_usd duration_ms
        occurred_at project_id prompt response system_prompt
      ].freeze
      PERMITTED_EVENT_NESTED = { messages: %i[role content], metadata: {} }.freeze

      before_action :require_organization!
      # Runs before the action bodies so a denial is a 403 from BaseController's
      # rescue_from (never swallowed into ingest's 422) and wins over payload 400s.
      before_action :authorize_create_event!

      # POST /api/v1/organizations/:organization_id/telemetry/ingest
      def ingest
        event_params = telemetry_params
        event_params[:organization_id] = current_organization.id
        # FR-22: the user is always the token owner; a body user_id is never permitted.
        event_params[:user_id] = current_user.id

        # Store raw event in MinIO
        raw_key = store_raw_event(request.raw_post)

        # Start Temporal workflow for processing
        workflow_result = start_ingestion_workflow(raw_key, event_params)

        render json: {
          data: {
            accepted: true,
            workflowId: workflow_result[:workflow_id],
            rawEventKey: raw_key
          }
        }, status: :accepted
      rescue StandardError => e
        Rails.logger.error "[Telemetry] Ingest failed: #{e.class.name} #{e.message}"
        render json: { error: "Processing failed" }, status: :unprocessable_content
      end

      # POST /api/v1/organizations/:organization_id/telemetry/batch
      def batch
        events = params[:events] || []
        if events.empty?
          return render json: { error: "Bad Request", message: "No events provided" }, status: :bad_request
        end

        if events.length > max_batch_size
          return render json: {
            error: "Bad Request",
            message: "Batch size exceeds maximum of #{max_batch_size}"
          }, status: :bad_request
        end

        results = events.map.with_index do |event, idx|
          process_batch_event(event, idx)
        end

        accepted_count = results.count { |r| r[:accepted] }
        failed_count = results.count { |r| !r[:accepted] }

        render json: {
          data: {
            total: events.length,
            accepted: accepted_count,
            failed: failed_count,
            results: results
          }
        }, status: :accepted
      end

      private

      def authorize_create_event!
        authorize! current_organization, to: :create_event?
      end

      def telemetry_params
        params.permit(*PERMITTED_EVENT_FIELDS, PERMITTED_EVENT_NESTED).to_h.symbolize_keys
      end

      def store_raw_event(raw_payload)
        RawEventStore.ensure_bucket_exists!
        RawEventStore.store(
          raw_payload,
          organization_id: current_organization.id,
          metadata: { content_type: request.content_type }
        )
      rescue StandardError => e
        Rails.logger.warn "[Telemetry] Raw event storage failed (continuing): #{e.message}"
        nil
      end

      def start_ingestion_workflow(raw_key, event_params)
        if raw_key.blank? || !Temporal::Client.accepting_workflows?
          return fallback_direct_insert(event_params)
        end

        workflow_id = "ingest-#{current_organization.id}-#{SecureRandom.uuid}"

        Temporal::Client.start_workflow(
          Temporal::Client::INGESTION_SANITIZATION_WORKFLOW,
          workflow_id: workflow_id,
          args: {
            raw_event_key: raw_key,
            raw_event_bucket: ENV.fetch("RAW_EVENTS_BUCKET", "raw-events"),
            event: event_params.merge(
              organization_id: current_organization.id,
              occurred_at: event_params[:occurred_at] || Time.current.iso8601
            )
          }
        )

        { workflow_id: workflow_id }
      rescue StandardError => e
        Rails.logger.warn "[Telemetry] Temporal workflow failed, falling back to direct insert: #{e.message}"
        fallback_direct_insert(event_params)
      end

      def fallback_direct_insert(event_params)
        attributes = {
          user_id: event_params[:user_id],
          project_id: event_params[:project_id],
          tool_name: event_params[:tool_name],
          event_type: event_params[:event_type],
          model: event_params[:model],
          tokens_in: event_params[:tokens_in],
          tokens_out: event_params[:tokens_out],
          cost_usd: event_params[:cost_usd],
          duration_ms: event_params[:duration_ms],
          occurred_at: event_params[:occurred_at] || Time.current,
          metadata: event_params[:metadata] || {}
        }
        event = current_organization.tool_events.create!(
          ToolEvents::CanonicalColumns.stamp(attributes, ingest_channel: "other")
        )

        { workflow_id: nil, tool_event_id: event.id, fallback: true }
      end

      def process_batch_event(event, index)
        event_params = event.permit(*PERMITTED_EVENT_FIELDS, PERMITTED_EVENT_NESTED).to_h.symbolize_keys

        event_params[:organization_id] = current_organization.id
        # FR-22: the user is always the token owner; a body user_id is never permitted.
        event_params[:user_id] = current_user.id

        raw_key = store_raw_event(event.to_json)
        result = start_ingestion_workflow(raw_key, event_params)

        { index: index, accepted: true, workflow_id: result[:workflow_id] }
      rescue StandardError => e
        # Per-event failures are returned to the client, so the reason stays generic here;
        # the exception detail is only ever written to the server log.
        Rails.logger.error "[Telemetry] Batch event #{index} failed: #{e.class.name} #{e.message}"
        { index: index, accepted: false, error: "Processing failed" }
      end

      def max_batch_size
        ENV.fetch("TELEMETRY_MAX_BATCH_SIZE", 100).to_i
      end
    end
  end
end
