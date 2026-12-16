# frozen_string_literal: true

require "temporalio/client"

module Temporal
  class Client
    # Must match the workflow name registered on the Temporal worker (see ingestion_worker.rb).
    INGESTION_SANITIZATION_WORKFLOW = "IngestionSanitizationWorkflow"
    # Classifies and captures the content of an event that already exists (Aixle Flow, FLOW-fix).
    EXISTING_EVENT_SANITIZATION_WORKFLOW = "ExistingEventSanitizationWorkflow"

    class << self
      # id_reuse_policy: a Temporalio::WorkflowIDReusePolicy (e.g. ALLOW_DUPLICATE_FAILED_ONLY:
      # a start whose id is running or finished raises Temporalio::Error::WorkflowAlreadyStartedError).
      def start_workflow(workflow_class, workflow_id:, args: nil, task_queue: nil, execution_timeout: nil,
                         id_reuse_policy: nil)
        opts = {
          id: workflow_id,
          task_queue: task_queue || default_task_queue
        }
        opts[:execution_timeout] = execution_timeout if execution_timeout
        opts[:id_reuse_policy] = id_reuse_policy if id_reuse_policy

        client.start_workflow(
          workflow_class,
          args,
          **opts
        )
      end

      def execute_workflow(workflow_class, workflow_id:, args: nil, task_queue: nil)
        client.execute_workflow(
          workflow_class,
          args,
          id: workflow_id,
          task_queue: task_queue || default_task_queue
        )
      end

      def get_workflow_handle(workflow_id, run_id: nil)
        client.workflow_handle(workflow_id, run_id: run_id)
      end

      def query_workflow(workflow_id, query_name, run_id: nil)
        handle = get_workflow_handle(workflow_id, run_id: run_id)
        handle.query(query_name)
      end

      def signal_workflow(workflow_id, signal_name, args: nil, run_id: nil)
        handle = get_workflow_handle(workflow_id, run_id: run_id)
        handle.signal(signal_name, args)
      end

      def cancel_workflow(workflow_id, run_id: nil)
        handle = get_workflow_handle(workflow_id, run_id: run_id)
        handle.cancel
      end

      def terminate_workflow(workflow_id, reason: nil, run_id: nil)
        handle = get_workflow_handle(workflow_id, run_id: run_id)
        handle.terminate(reason)
      end

      def connected?
        client.present?
      rescue StandardError
        false
      end

      def workers_polling?(task_queue = nil)
        queue = task_queue || default_task_queue
        cache_key = "temporal_pollers_#{queue}"

        cached = Rails.cache.read(cache_key)
        return cached unless cached.nil?

        polling = begin
          request = Temporalio::Api::WorkflowService::V1::DescribeTaskQueueRequest.new(
            namespace: namespace,
            task_queue: Temporalio::Api::TaskQueue::V1::TaskQueue.new(name: queue)
          )
          response = client.connection.workflow_service.describe_task_queue(request)
          response.pollers.any?
        rescue StandardError => e
          Rails.logger.warn("[Temporal] workers_polling? check failed: #{e.class} — #{e.message}")
          false
        end

        Rails.cache.write(cache_key, polling, expires_in: polling ? 5.seconds : 1.second)
        polling
      end

      # Backpressure gate: only start a new workflow when workers are polling AND
      # the number of in-flight (Running) workflows is below TEMPORAL_MAX_INFLIGHT.
      # Prevents runaway workflow creation from piling up backlog that can overwhelm
      # the Temporal persistence DB when workers can't drain fast enough.
      def accepting_workflows?(task_queue = nil)
        workers_polling?(task_queue) && !inflight_saturated?
      end

      # True when Running workflows >= cap, or when the count probe is slow/erroring
      # (a degraded Temporal is treated as saturated → fail-safe to direct-insert fallback).
      # The count doubles as a latency health-gate via the deadline on the gRPC call.
      def inflight_saturated?
        cache_key = "temporal_inflight_count"

        count = Rails.cache.read(cache_key)
        if count.nil?
          count = running_workflow_count
          # Cache the probe outcome ~5s to avoid hammering the server on every request.
          # A nil count means the probe failed/timed out → cache a sentinel that is
          # treated as saturated, with a short TTL so recovery is picked up quickly.
          Rails.cache.write(cache_key, count || -1, expires_in: count.nil? ? 1.second : 5.seconds)
          count ||= -1
        end

        if count.negative?
          report_backpressure("degraded", count)
          true
        elsif count >= max_inflight
          report_backpressure("saturated", count)
          true
        else
          false
        end
      end

      def max_inflight
        ENV.fetch("TEMPORAL_MAX_INFLIGHT", "1000").to_i
      end

      def reset!
        @client = nil
      end

      private

      # Returns the count of Running workflows, or nil if the probe is slow/errors
      # (nil signals a degraded server to the caller). The gRPC deadline doubles as a
      # latency health-gate: a server too slow to answer in time is treated as unhealthy.
      def running_workflow_count
        request = Temporalio::Api::WorkflowService::V1::CountWorkflowExecutionsRequest.new(
          namespace: namespace,
          query: "ExecutionStatus='Running'"
        )
        response = client.connection.workflow_service.count_workflow_executions(
          request,
          rpc_options: Temporalio::Client::RPCOptions.new(timeout: inflight_probe_timeout)
        )
        response.count
      rescue StandardError => e
        Rails.logger.warn("[Temporal] inflight count probe failed: #{e.class} — #{e.message}")
        nil
      end

      def inflight_probe_timeout
        ENV.fetch("TEMPORAL_INFLIGHT_PROBE_TIMEOUT", "0.5").to_f
      end

      # Surface backpressure to Rollbar so a prolonged overload is visible, but
      # dedup to at most one event per reason per minute — the gate trips on every
      # request while saturated, and un-throttled reporting would flood Rollbar.
      def report_backpressure(reason, count)
        dedup_key = "temporal_backpressure_reported_#{reason}"
        return if Rails.cache.read(dedup_key)

        Rails.cache.write(dedup_key, true, expires_in: 60.seconds)
        Rollbar.warning(
          "Temporal backpressure: refusing new workflows",
          reason: reason, # "saturated" (hit cap) or "degraded" (count probe failed/timed out)
          running_count: count,
          max_inflight: max_inflight
        )
      rescue StandardError => e
        Rails.logger.warn("[Temporal] backpressure report failed: #{e.class} — #{e.message}")
      end

      def client
        @client ||= build_client
      end

      def build_client
        Temporalio::Client.connect(
          host,
          namespace,
          data_converter: data_converter
        )
      end

      # Payloads (and failure messages) are encrypted before they reach Temporal, so its
      # history and UI hold no prompt text (FLOW-fix). The worker uses the same codec
      # (temporal/workers/ingestion_worker.rb).
      def data_converter
        codec = Temporal::PayloadEncryptionCodec.new
        Temporalio::Converters::DataConverter.new(
          payload_codec: codec,
          failure_converter: Temporalio::Converters::FailureConverter.new(
            encode_common_attributes: Temporal::PayloadEncryptionCodec.enabled?
          )
        )
      end

      def host
        ENV.fetch("TEMPORAL_HOST", "localhost:7233")
      end

      def namespace
        ENV.fetch("TEMPORAL_NAMESPACE", "default")
      end

      def default_task_queue
        ENV.fetch("TEMPORAL_TASK_QUEUE", "db90-tasks")
      end
    end
  end
end
