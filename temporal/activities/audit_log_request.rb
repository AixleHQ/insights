require "net/http"
require "json"

module Activities
  # POST /api/internal/audit_logs: the classification and sanitization outcome of one
  # tool_event. Shared by PersistenceActivity (event created by the workflow) and
  # AuditExistingEventActivity (event already written, Aixle Flow).
  module AuditLogRequest
    private

    def create_audit_log(api_url, api_key, tool_event_id:, organization_id:, raw_event_key:, classification:, sanitization:, workflow_id:)
      uri = URI("#{api_url}/api/internal/audit_logs")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = 5
      http.read_timeout = 10

      request = Net::HTTP::Post.new(uri)
      request["Authorization"] = "Bearer #{api_key}" if api_key
      request["Content-Type"] = "application/json"
      # Extract classification labels from detections
      classification_labels = (classification["detections"] || []).map do |d|
        "#{d['category']}/#{d['pattern']}"
      end.uniq

      # Extract sanitization actions from changes
      sanitization_actions = (sanitization["changes"] || []).map do |c|
        c["action"]
      end.uniq

      request.body = {
        audit_log: {
          tool_event_id: tool_event_id,
          organization_id: organization_id,
          raw_event_key: raw_event_key,
          risk_level: classification["risk_level"],
          temporal_workflow_id: workflow_id,
          classification_labels: classification_labels,
          sanitization_actions: sanitization_actions,
          confidence_score: [classification["risk_score"].to_f / 10.0, 1.0].min, # Normalize to 0-1, cap at 1
          metadata: {
            "risk_score" => classification["risk_score"],
            "detections" => classification["detections"],
            "detection_summary" => classification["detection_summary"],
            "sanitization_changes" => sanitization["changes"],
            "change_count" => sanitization["change_count"]
          }
        }
      }.to_json

      response = http.request(request)

      unless response.code.to_i == 201
        raise "Failed to create audit log (HTTP #{response.code}): #{response.body}"
      end

      JSON.parse(response.body)["data"]
    end
  end
end
