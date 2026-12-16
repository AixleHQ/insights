# frozen_string_literal: true

module Api
  module V1
    class IngestController < ActionController::API
      include IngestTokenAuthentication
      include IngestRateLimiter
      include ProjectContributionEnforcement
      include ToolAccountActivation

      # POST /api/v1/ingest/events
      def create
        event_params = permitted_params

        # Back-compat: detect raw Claude Code hook payloads (no jq transform applied)
        # and map them to structured fields before processing.
        if event_params[:event_type].blank?
          event_params.merge!(extract_claude_code_hook_params)
        end

        org = @tool_account.organization
        event_params[:organization_id] = org.id
        event_params[:user_id] = @tool_account.user.id
        event_params[:tool_name] = @tool_account.tool_name
        event_params[:event_type] = event_params[:event_type].presence || "other"
        event_params[:ingest_channel] = "package"
        event_params[:project_id] = resolve_project_id!(event_params[:project_id])
        enforce_repository_attribution!(event_params)

        raw_key = store_raw_event(request.raw_post, org)
        workflow_result = start_ingestion_workflow(raw_key, event_params, org)
        activate_tool_account_if_needed!

        data = { accepted: true, rawEventKey: raw_key }
        data[:workflowId] = workflow_result[:workflow_id] if workflow_result[:workflow_id]
        data[:fallback] = true if workflow_result[:fallback]
        render json: { data: data }, status: :accepted
      rescue ProjectContributionEnforcement::ProjectContributionDenied
        render json: { error: "Forbidden", code: "project_role_required" }, status: :forbidden
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.warn "[Ingest] Validation failed: #{e.message}"
        render json: {
          error: "Unprocessable Entity",
          errors: e.record.errors.to_hash(true).transform_values { |msgs| msgs.map { |m| m.is_a?(Hash) ? m[:message] : m } }
        }, status: :unprocessable_content
      rescue ActionController::ParameterMissing, JSON::ParserError => e
        # A JSON parser message quotes the body; the missing-parameter message names a key only.
        Rails.logger.warn "[Ingest] Bad request: #{e.is_a?(JSON::ParserError) ? e.class.name : e.message}"
        render json: { error: "Bad Request", message: e.message }, status: :bad_request
      end

      # NOTE: Programming errors (NoMethodError, ArgumentError, NameError, etc.)
      # are intentionally NOT rescued here. They must bubble up to Rails' default
      # 500 handler so error-tracking (Sentry, etc.) can surface them — otherwise
      # bugs are silently masked as 422 responses and ingest clients incorrectly
      # treat them as their own bad input.

      private

      private

      # Repository attribution is additive, never blocking (mirrors project_id):
      # a malformed or out-of-scope repository_id is silently stripped so a stale
      # CLI never gets a hard failure over attribution metadata.
      def enforce_repository_attribution!(event_params)
        rid = event_params[:repository_id]
        return if rid.blank?

        if rid !~ /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
          event_params.delete(:repository_id)
          Rails.logger.warn("[Ingest] repository_id #{rid.inspect} is not a valid UUID — stripped")
          return
        end

        return if accessible_repositories.exists?(id: rid)

        event_params.delete(:repository_id)
        Rails.logger.warn("[Ingest] repository_id #{rid} not accessible — stripped")
      end

      # Repositories the token principal may attribute events to: those in the
      # token's organization or owned by the token user.
      def accessible_repositories
        org = @tool_account.organization
        user = @tool_account.user
        Repository.where(organization_id: org.id).or(Repository.where(owner_id: user.id))
      end

      def store_raw_event(raw_payload, org)
        RawEventStore.ensure_bucket_exists!
        RawEventStore.store(
          raw_payload,
          organization_id: org.id,
          metadata: { content_type: request.content_type }
        )
      rescue StandardError => e
        Rails.logger.warn(
          structured_log_line(
            "ingest_raw_storage_failed",
            organization_id: org.id,
            error_class: e.class.name,
            message: e.message
          )
        )
        Rails.error.report(e, context: { component: "ingest", stage: "raw_storage", organization_id: org.id }, handled: true)
        nil
      end

      def start_ingestion_workflow(raw_key, event_params, org)
        # NOTE: The Temporal worker that completes this workflow is responsible for
        # broadcasting via EventsChannel after the upsert. The fallback path below
        # handles the broadcast inline when Temporal is unavailable.
        if raw_key.blank?
          log_fallback!(reason: "raw_key_missing", organization_id: org.id)
          return fallback_direct_insert(event_params, org)
        end

        unless Temporal::Client.accepting_workflows?
          log_fallback!(reason: "temporal_not_accepting", organization_id: org.id)
          return fallback_direct_insert(event_params, org)
        end

        workflow_id = "ingest-#{org.id}-#{SecureRandom.uuid}"

        Temporal::Client.start_workflow(
          Temporal::Client::INGESTION_SANITIZATION_WORKFLOW,
          workflow_id: workflow_id,
          args: {
            raw_event_key: raw_key,
            raw_event_bucket: ENV.fetch("RAW_EVENTS_BUCKET", "raw-events"),
            event: event_params.merge(
              organization_id: org.id,
              occurred_at: event_params[:occurred_at] || Time.current.iso8601
            )
          },
          execution_timeout: 300
        )

        { workflow_id: workflow_id }
      rescue StandardError => e
        log_fallback!(
          reason: "temporal_unavailable",
          organization_id: org.id,
          error_class: e.class.name,
          log_only: { message: e.message }
        )
        Rollbar.error(e, component: "ingest", stage: "temporal_start", organization_id: org.id)
        fallback_direct_insert(event_params, org)
      end

      # The direct-insert fallback bypasses the sanitization workflow (classification +
      # PII scrubbing). This is acceptable as a recovery path but MUST be observable so
      # ops can detect prolonged degraded ingest. Every fallback emits a structured
      # WARN log with a stable event key (`ingest_fallback_taken`) plus a Rollbar
      # warning so the on-call team can see fallback volume and trends.
      # AIX-714: `log_only` never reaches Rollbar. A String first argument makes
      # rollbar-gem build body.message (item.rb:272-278) rather than body.trace, and
      # RollbarPrivacySanitizer walks only :trace/:trace_chain — so anything passed
      # here as `extra` is egressed verbatim. Exception text goes in `log_only`; the
      # adjacent Rollbar.error(e, ...) already reports the exception itself through
      # the channel the sanitizer does cover.
      def log_fallback!(reason:, organization_id:, log_only: {}, **extra)
        Rails.logger.warn(
          structured_log_line(
            "ingest_fallback_taken",
            reason: reason,
            organization_id: organization_id,
            **extra,
            **log_only
          )
        )
        Rollbar.warning(
          "Ingest fallback taken",
          reason: reason,
          organization_id: organization_id,
          **extra
        )
      end

      def structured_log_line(event, **fields)
        "[Ingest] event=#{event} " + fields.map { |k, v| "#{k}=#{v.inspect}" }.join(" ")
      end

      def fallback_direct_insert(event_params, org)
        attributes = {
          organization_id: org.id,
          user_id: event_params[:user_id],
          project_id: event_params[:project_id],
          repository_id: event_params[:repository_id],
          tool_name: event_params[:tool_name],
          ingest_channel: event_params[:ingest_channel],
          event_type: event_params[:event_type],
          model: event_params[:model],
          tokens_in: event_params[:tokens_in],
          tokens_out: event_params[:tokens_out],
          tokens_total: event_params[:tokens_total],
          cost_usd: event_params[:cost_usd],
          duration_ms: event_params[:duration_ms],
          occurred_at: event_params[:occurred_at] || Time.current,
          metadata: event_params[:metadata] || {}
        }
        attributes.merge!(event_params.slice(:cache_read_tokens, :cache_write_tokens, :base_input_tokens))
        result = ToolEvents::Upsert.call(attributes)
        tool_event = result[:tool_event]

        begin
          EventsChannel.broadcast_new_event(org.id, tool_event)
        rescue StandardError => e
          Rails.logger.warn "[Ingest] ActionCable broadcast failed: #{e.message}"
        end

        { workflow_id: nil, tool_event_id: tool_event.id, fallback: true }
      end

      def permitted_params
        params.permit(
          :tool_name, :event_type, :model, :tokens_in, :tokens_out, :tokens_total,
          :cost_usd, :duration_ms, :occurred_at, :project_id, :repository_id,
          :cache_read_tokens, :cache_write_tokens, :base_input_tokens,
          metadata: {}
        ).to_h.symbolize_keys
      end

      # Detect and map raw Claude Code hook payloads.
      # Claude Code sends PostToolUse events as:
      #   { session_id, tool_name, tool_input, tool_response }
      # and Stop events as:
      #   { session_id, stop_hook_active, usage?, total_cost_usd? }
      # Neither matches the standard ingest schema, so we map the fields here.
      def extract_claude_code_hook_params
        return {} unless params[:session_id].present?

        if params.key?(:tool_input) && params.key?(:tool_response)
          # PostToolUse: record a tool_use event with session metadata
          {
            event_type: "tool_use",
            metadata: { "session_id" => params[:session_id], "hook_tool" => params[:tool_name] }.compact
          }
        elsif params.key?(:stop_hook_active)
          usage = params[:usage]&.to_unsafe_h || {}
          metadata = { "session_id" => params[:session_id] }
          cache_read = usage["cache_read_input_tokens"].to_i
          cache_write = usage["cache_creation_input_tokens"].to_i
          metadata["cache_read_tokens"] = cache_read if cache_read > 0
          metadata["cache_write_tokens"] = cache_write if cache_write > 0
          raw_input = usage["input_tokens"].to_i
          base_input = raw_input > 0 ? [ raw_input - cache_read - cache_write, 0 ].max : nil
          {
            event_type: "chat",
            model: params[:model],
            tokens_in: base_input,
            tokens_out: usage["output_tokens"],
            cost_usd: params[:total_cost_usd] || params[:total_cost],
            metadata: metadata.compact
          }.compact
        else
          {}
        end
      end
    end
  end
end
