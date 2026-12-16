# frozen_string_literal: true

module Api
  module V1
    class OtelController < ActionController::API
      include OtelTokenAuthentication
      include ToolAccountActivation
      include IngestRateLimiter
      include ProjectContributionEnforcement

      DEBUG_SEVERITY_RANGE = (1..8)

      def logs
        entries = log_records
        project_id, repository_id = resolve_attribution
        unrecognised = entries.select { |entry| ingest_log_record(entry, project_id, repository_id) }
        log_unrecognised_records!(unrecognised, entries.size) if unrecognised.any?
        touch_connector_sync!
        activate_tool_account_if_needed! if entries.any?
        render json: { data: { accepted: true, count: entries.size, unrecognised: unrecognised.size } },
               status: :accepted
      end

      def metrics
        Rails.logger.info("[Otel] metrics payload received (#{request.raw_post.bytesize} bytes) — not persisted")
        render json: { data: { accepted: true } }, status: :accepted
      end

      def traces
        Rails.logger.info("[Otel] traces payload received (#{request.raw_post.bytesize} bytes) — not persisted")
        render json: { data: { accepted: true } }, status: :accepted
      end

      private

      def rate_limit_increment_amount
        return 1 unless action_name == "logs"

        [ log_records.size, 1 ].max
      end

      def otlp_body
        @otlp_body ||= JSON.parse(decoded_body)
      rescue JSON::ParserError => e
        # The parser's message quotes the body (prompts included): log its class and size only.
        Rails.logger.warn("[Otel] Failed to parse OTLP body: #{e.class.name} bytes=#{request.content_length.to_i}")
        {}
      end

      def decoded_body
        raw = request.raw_post
        return raw unless request.headers["Content-Encoding"].to_s.include?("gzip")

        Zlib::GzipReader.new(StringIO.new(raw)).read
      end

      def log_records
        @log_records ||= otlp_body.fetch("resourceLogs", []).flat_map do |resource_log|
          resource_attributes = flat_resource_attributes(resource_log)
          resource_log.fetch("scopeLogs", []).flat_map do |scope_log|
            scope_log.fetch("logRecords", []).filter_map do |record|
              next if implementation_noise?(record)

              { record: record, resource_attributes: resource_attributes }
            end
          end
        end
      end

      def implementation_noise?(record)
        record["attributes"].blank? && DEBUG_SEVERITY_RANGE.cover?(record["severityNumber"].to_i)
      end

      def flat_resource_attributes(resource_log)
        (resource_log.dig("resource", "attributes") || []).each_with_object({}) do |attribute, memo|
          value = attribute["value"] || {}
          memo[attribute["key"]] = value["stringValue"] || value["intValue"] ||
                                    value["doubleValue"] || value["boolValue"]
        end
      end

      def resource_attribute_user_id
        return nil unless action_name == "logs"

        resource_attribute("user_id")
      end

      def otlp_project_id
        header_project_id || resource_attribute_project_id
      end

      # AIX-859: linked repository (resolved from the request git remote) wins over
      # the marker project id. Returns [project_id, repository_id]. When the remote and
      # the marker point to different projects the mismatch is logged. No 403 — org
      # viewers' and non-members' usage is stored unattributed (FR-23).
      def resolve_attribution
        marker_project_id = resolve_project_id_without_role_check!(otlp_project_id)
        repository = resolve_repository
        log_remote_resolution(repository)

        # Unknown remote, or a repository that is not linked to an active project
        # (e.g. a connector repo synced but never attached): the marker wins.
        return [ marker_project_id, nil ] unless attributable_repository?(repository)

        if marker_project_id.present? && marker_project_id != repository.project_id
          Rails.logger.info(structured_log_line(
            "otel.attribution_mismatch",
            organization_id: @organization.id,
            marker_project_id: marker_project_id,
            remote_project_id: repository.project_id,
            repository_id: repository.id
          ))
        end

        [ repository.project_id, repository.id ]
      end

      def resolve_repository
        remote = otlp_git_remote
        return nil if remote.blank?

        Repositories::RemoteResolver.new(
          organization_id: @organization&.id,
          user_id: @ingest_user&.id
        ).call(remote)
      end

      def attributable_repository?(repository)
        repository&.project_id.present? && repository.project&.is_active?
      end

      # Diagnosability (AIX-859 QA): event metadata does not carry the remote, so
      # record what arrived and what it resolved to. Credentials are stripped by
      # normalization; local paths are never logged.
      def log_remote_resolution(repository)
        remote = normalized_otlp_git_remote
        return if remote.nil?

        Rails.logger.info(structured_log_line(
          "otel.git_remote_resolution",
          organization_id: @organization&.id,
          git_remote: remote,
          repository_id: repository&.id,
          repository_project_id: repository&.project_id
        ))
      end

      # Keep the received remote on the event so attribution can be checked from
      # the event itself (AIX-859 QA). Normalized, credentials stripped; only
      # https remotes, so a local filesystem path is never stored.
      def stamp_git_remote!(event_params)
        remote = normalized_otlp_git_remote
        return if remote.nil?

        event_params[:metadata] = (event_params[:metadata] || {}).merge("git_remote" => remote)
      end

      def normalized_otlp_git_remote
        return @normalized_otlp_git_remote if defined?(@normalized_otlp_git_remote)

        remote = Project.normalize_git_remote(otlp_git_remote)
        @normalized_otlp_git_remote = remote&.start_with?("https://") ? remote : nil
      end

      def otlp_git_remote
        request.headers["X-Aixle-Insights-Git-Remote"].presence || resource_attribute("git_remote")
      end

      def header_project_id
        request.headers["X-Aixle-Insights-Project-Id"].presence
      end

      def resource_attribute_project_id
        resource_attribute("project_id")
      end

      def resource_attribute(key)
        otlp_body.fetch("resourceLogs", []).each do |resource_log|
          value = flat_resource_attributes(resource_log)[key]
          return value if value.present?
        end
        nil
      end

      def ingest_log_record(entry, project_id, repository_id)
        record = entry[:record]
        builder = OtelEvents::EventBuilder.for(
          record: record, resource_attributes: entry[:resource_attributes]
        )
        result = builder.call(
          record, organization: @organization, user: @ingest_user,
                  project_id: project_id, repository_id: repository_id
        )
        stamp_git_remote!(result[:event_params])

        raw_key = store_raw_event(result[:raw_record], result[:attrs])
        start_ingestion_workflow(raw_key, result[:event_params])

        builder.is_a?(OtelEvents::GenericEventBuilder)
      end

      def log_unrecognised_records!(unrecognised, batch_size)
        context = {
          organization_id: @organization.id,
          service_names: service_names_of(unrecognised),
          count: unrecognised.size,
          batch_size: batch_size
        }

        Rails.logger.info(structured_log_line("otel.unrecognised_tool", **context))
        Rollbar.info("OTLP records from an unrecognised tool", **context)
      end

      def service_names_of(entries)
        entries.filter_map { |entry| entry[:resource_attributes]["service.name"] }.uniq.presence || [ "unknown" ]
      end

      def structured_log_line(event, **fields)
        "[Otel] event=#{event} " + fields.map { |key, value| "#{key}=#{value.inspect}" }.join(" ")
      end

      def store_raw_event(record, attrs)
        payload = record.merge("metadata" => attrs)
        org = @organization

        RawEventStore.ensure_bucket_exists!
        RawEventStore.store(
          payload.to_json,
          organization_id: org.id,
          metadata: { content_type: "application/json", source: "otel" }
        )
      rescue StandardError => e
        Rails.logger.warn("[Otel] Raw event storage failed (continuing): #{e.message}")
        Rails.error.report(e, context: { component: "otel", stage: "raw_storage", organization_id: org.id }, handled: true)
        nil
      end

      def start_ingestion_workflow(raw_key, event_params)
        org = @organization

        if raw_key.blank? || !Temporal::Client.accepting_workflows?
          return fallback_direct_insert(event_params)
        end

        workflow_id = "otel-#{org.id}-#{SecureRandom.uuid}"

        Temporal::Client.start_workflow(
          Temporal::Client::INGESTION_SANITIZATION_WORKFLOW,
          workflow_id: workflow_id,
          args: {
            "raw_event_key" => raw_key,
            "raw_event_bucket" => ENV.fetch("RAW_EVENTS_BUCKET", "raw-events"),
            "event" => event_params.stringify_keys
          },
          execution_timeout: 300
        )

        { workflow_id: workflow_id }
      rescue StandardError => e
        Rails.logger.warn("[Otel] Temporal workflow failed, falling back to direct insert: #{e.message}")
        Rollbar.error(e, component: "otel", stage: "temporal_start", organization_id: org.id)
        fallback_direct_insert(event_params)
      end

      def fallback_direct_insert(event_params)
        result = ToolEvents::Upsert.call(event_params)
        { workflow_id: nil, tool_event_id: result[:tool_event].id, fallback: true }
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.warn("[Otel] Direct insert validation failed: #{e.message}")
        Rollbar.error(e, component: "otel", stage: "direct_insert", organization_id: @organization&.id)
        { workflow_id: nil, fallback: true, error: "validation_failed" }
      end

      def touch_connector_sync!
        return if @connector.nil?

        cache_key = "otel:last_sync:#{@connector.id}"
        return if Rails.cache.exist?(cache_key)

        Rails.cache.write(cache_key, true, expires_in: 1.minute)
        @connector.update_columns(last_sync_at: Time.current, status: "connected", last_error: nil)
      end
    end
  end
end
