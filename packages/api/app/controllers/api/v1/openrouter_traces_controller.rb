# frozen_string_literal: true

module Api
  module V1
    # Receives OpenRouter Broadcast Webhook traces in OTLP JSON format.
    #
    # OpenRouter sends a POST after every API request made through a connector
    # that has Broadcast > Webhook enabled in its OpenRouter account settings.
    # The payload is an OTLP resourceSpans envelope; each span corresponds to
    # one generation (one API call).
    #
    # Route: POST /api/v1/webhooks/openrouter_traces/:webhook_token
    # Auth: public endpoint — no Keycloak JWT required.
    #       Connector is resolved via :webhook_token in the URL path; an unknown,
    #       inactive or non-openrouter token is rejected with 404.
    #       When connector.webhook_secret is set, the raw body must carry a valid
    #       HMAC-SHA256 signature in X-Openrouter-Signature (hex, optional "sha256=").
    class OpenrouterTracesController < ApplicationController
      skip_before_action :authenticate_user!
      skip_before_action :set_current_organization

      TEST_CONNECTION_HEADER = "X-Test-Connection"

      # POST /api/v1/webhooks/openrouter_traces/:webhook_token
      def receive
        # path_parameters, not params: reading params would parse the JSON body
        # before the signature has been verified.
        connector = OrganizationConnector
                      .by_webhook_token(request.path_parameters[:webhook_token])
                      .where(connector_type: "openrouter", is_active: true)
                      .first

        unless connector
          # AIX-716: log nothing derived from :webhook_token — it is the sole
          # authenticator for this endpoint, which is JWT-excluded and therefore
          # reachable unauthenticated, so any caller can drive this line at will.
          # request_id is unique per request and safe to write, which keeps the
          # line useful for correlating a burst without disclosing a credential.
          Rails.logger.warn("[OpenrouterTraces] No active connector for the supplied webhook token (request_id=#{request.request_id})")
          return render json: { error: "Connector not found" }, status: :not_found
        end

        # OpenRouter sends a test request on webhook setup — acknowledge and stop.
        # Resolved after the token so an unknown token never gets an ack.
        if request.headers[TEST_CONNECTION_HEADER] == "true"
          return render json: { received: true }, status: :ok
        end

        # Verify against the raw bytes, before the payload is parsed.
        if connector.webhook_secret.to_s.strip.present?
          Webhooks::OpenrouterVerifier.verify!(
            payload: request.raw_post,
            signature: Webhooks::OpenrouterVerifier.extract_signature(request),
            secret: connector.webhook_secret
          )
        end

        payload = parse_otlp_payload
        return render json: { error: "Invalid payload" }, status: :bad_request if payload.nil?

        OpenrouterTraceJob.perform_async(connector.id, payload.to_json)

        render json: { received: true }, status: :accepted
      rescue Webhooks::SignatureInvalidError, Webhooks::SignatureMissingError
        render json: { error: "Invalid signature" }, status: :unauthorized
      rescue ActionDispatch::Http::Parameters::ParseError
        render json: { error: "Invalid payload" }, status: :bad_request
      rescue StandardError => e
        Rails.logger.error("[OpenrouterTraces] Unexpected error: #{e.class} #{e.message}")
        render json: { error: "Processing failed" }, status: :internal_server_error
      end

      private

      def parse_otlp_payload
        return nil unless request.content_type&.include?("application/json")
        JSON.parse(request.raw_post)
      rescue JSON::ParserError
        nil
      end
    end
  end
end
