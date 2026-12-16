# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::OpenrouterTraces", type: :request do
  let(:organization) { create(:organization) }

  let(:connector) do
    create(:organization_connector,
      organization: organization,
      connector_type: "openrouter",
      access_token: "or-management-key-test-12345",
      is_active: true,
      webhook_active: true)
  end

  let(:webhook_token) { connector.webhook_token }

  let(:valid_payload) do
    {
      resourceSpans: [
        {
          resource: { attributes: [] },
          scopeSpans: [
            {
              spans: [
                {
                  traceId: "abc123def456abc1",
                  spanId: "span001",
                  name: "chat",
                  startTimeUnixNano: "1746355200000000000",
                  endTimeUnixNano: "1746355202000000000",
                  attributes: [
                    { key: "gen_ai.request.model", value: { stringValue: "openai/gpt-4o" } },
                    { key: "gen_ai.usage.prompt_tokens", value: { intValue: 150 } },
                    { key: "gen_ai.usage.completion_tokens", value: { intValue: 75 } },
                    { key: "openrouter.generation.cost", value: { doubleValue: 0.00225 } },
                    { key: "gen_ai.openrouter.provider_name", value: { stringValue: "OpenAI" } }
                  ]
                }
              ]
            }
          ]
        }
      ]
    }
  end

  def post_trace(token: webhook_token, payload: valid_payload, headers: {})
    post "/api/v1/webhooks/openrouter_traces/#{token}",
         params: payload.to_json,
         headers: { "Content-Type" => "application/json" }.merge(headers)
  end

  def signed_headers(body, secret, prefix: "")
    {
      "Content-Type" => "application/json",
      "X-Openrouter-Signature" => "#{prefix}#{OpenSSL::HMAC.hexdigest('SHA256', secret, body)}"
    }
  end

  def post_raw(body, headers:, token: webhook_token)
    post "/api/v1/webhooks/openrouter_traces/#{token}", params: body, headers: headers
  end

  before { connector }

  describe "POST /api/v1/webhooks/openrouter_traces/:webhook_token" do
    context "when OpenRouter sends a test connection request" do
      it "returns 200 without enqueuing a job" do
        expect(OpenrouterTraceJob).not_to receive(:perform_async)

        post_trace(headers: { "X-Test-Connection" => "true" })

        expect(response).to have_http_status(:ok)
        expect(json_response[:received]).to be true
      end
    end

    context "with a valid payload and no HMAC secret" do
      it "returns 202 and enqueues OpenrouterTraceJob" do
        allow(OpenrouterTraceJob).to receive(:perform_async)

        post_trace

        expect(response).to have_http_status(:accepted)
        expect(json_response[:received]).to be true
        expect(OpenrouterTraceJob).to have_received(:perform_async)
      end

      it "passes connector_id and payload_json to the job" do
        allow(OpenrouterTraceJob).to receive(:perform_async)

        post_trace

        expect(OpenrouterTraceJob).to have_received(:perform_async) do |cid, payload_json|
          expect(cid).to eq(connector.id)
          expect(JSON.parse(payload_json)).to include("resourceSpans")
        end
      end
    end

    context "when the HMAC secret is set on the connector" do
      let(:secret) { "webhook-shared-secret" }
      let(:body) { valid_payload.to_json }

      before do
        connector.update!(webhook_secret: secret)
        allow(OpenrouterTraceJob).to receive(:perform_async)
      end

      it "returns 202 and enqueues when the bare-hex signature matches the raw body" do
        post_raw(body, headers: signed_headers(body, secret))

        expect(response).to have_http_status(:accepted)
        expect(OpenrouterTraceJob).to have_received(:perform_async).with(connector.id, anything)
      end

      it "accepts a sha256= prefixed (and upper-case) signature" do
        post_raw(body, headers: signed_headers(body, secret, prefix: "sha256="))
        expect(response).to have_http_status(:accepted)

        headers = signed_headers(body, secret)
        headers["X-Openrouter-Signature"] = headers["X-Openrouter-Signature"].upcase
        post_raw(body, headers: headers)
        expect(response).to have_http_status(:accepted)
      end

      it "returns 401 when the signature header is missing" do
        post_trace

        expect(response).to have_http_status(:unauthorized)
        expect(json_error).to eq("Invalid signature")
        expect(OpenrouterTraceJob).not_to have_received(:perform_async)
      end

      it "returns 401 when the digest is wrong, without echoing secret or digest" do
        post_raw(body, headers: signed_headers(body, "other-secret"))

        expect(response).to have_http_status(:unauthorized)
        expect(response.body).not_to include(secret)
        expect(response.body).not_to include(webhook_token)
        expect(OpenrouterTraceJob).not_to have_received(:perform_async)
      end

      it "returns 401 for the old plain X-Webhook-Secret header" do
        post_trace(headers: { "X-Webhook-Secret" => secret })

        expect(response).to have_http_status(:unauthorized)
      end

      [ "garbage", "abc123", "zz" * 32, "sha256=#{"0" * 64}", "sha256=short", "sha256=" ].each do |bad|
        it "returns 401 (not 500) for signature header #{bad.truncate(20).inspect}" do
          post_raw(body, headers: { "Content-Type" => "application/json", "X-Openrouter-Signature" => bad })

          expect(response).to have_http_status(:unauthorized)
        end
      end

      it "returns 401 when the signature was computed over a re-serialised body" do
        pretty = JSON.pretty_generate(valid_payload)
        post_raw(pretty, headers: signed_headers(valid_payload.to_json, secret))

        expect(response).to have_http_status(:unauthorized)
      end

      it "returns 202 for a pretty-printed body signed over those exact bytes" do
        pretty = JSON.pretty_generate(valid_payload)
        post_raw(pretty, headers: signed_headers(pretty, secret))

        expect(response).to have_http_status(:accepted)
      end

      it "acks a test-connection request without a signature and enqueues nothing" do
        post_trace(headers: { "X-Test-Connection" => "true" })

        expect(response).to have_http_status(:ok)
        expect(json_response[:received]).to be true
        expect(OpenrouterTraceJob).not_to have_received(:perform_async)
      end

      context "with a malformed JSON body" do
        let(:bad_body) { "not-valid-json{{{" }

        it "returns 401 when the signature is missing or invalid (checked before parsing)" do
          post_raw(bad_body, headers: { "Content-Type" => "application/json" })
          expect(response).to have_http_status(:unauthorized)

          post_raw(bad_body, headers: signed_headers("other", secret))
          expect(response).to have_http_status(:unauthorized)
        end

        it "returns 400 when the signature is valid" do
          post_raw(bad_body, headers: signed_headers(bad_body, secret))

          expect(response).to have_http_status(:bad_request)
        end
      end
    end

    context "when the connector secret is blank or whitespace" do
      it "treats it as token-only and returns 202 without a signature" do
        connector.update!(webhook_secret: "   ")
        allow(OpenrouterTraceJob).to receive(:perform_async)

        post_trace

        expect(response).to have_http_status(:accepted)
        expect(OpenrouterTraceJob).to have_received(:perform_async)
      end
    end

    context "when no connector matches the webhook_token" do
      it "returns 404" do
        post_trace(token: "unknown-token-that-does-not-exist")

        expect(response).to have_http_status(:not_found)
        expect(json_error).to eq("Connector not found")
      end

      it "returns 404 even for a test-connection request" do
        expect(OpenrouterTraceJob).not_to receive(:perform_async)

        post_trace(token: "unknown-token-that-does-not-exist", headers: { "X-Test-Connection" => "true" })

        expect(response).to have_http_status(:not_found)
      end

      it "does not enqueue a job" do
        expect(OpenrouterTraceJob).not_to receive(:perform_async)

        post_trace(token: "unknown-token-that-does-not-exist")
      end

      # AIX-716. The 64-char canary matters: the previous log line wrote
      # params[:webhook_token]&.first(8), so an 8-char assertion needs a token long
      # enough for a prefix to be distinguishable from the whole value.
      let(:canary_token) { "CANARY716".ljust(64, "a") }

      it "logs no part of the token, and correlates on the request id instead" do
        logged = []
        allow(Rails.logger).to receive(:warn) { |message| logged << message.to_s }

        post_trace(token: canary_token)

        line = logged.find { |message| message.include?("[OpenrouterTraces]") }

        expect(line).to be_present
        expect(line).not_to include(canary_token)
        expect(line).not_to include(canary_token.first(8))
        # Matched, not `include("request_id=")` — that substring is present even when
        # request_id is nil, so the weaker form cannot fail for the reason it exists.
        expect(line).to match(/request_id=[0-9a-f-]{8,}/)

        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(canary_token.first(8))
      end
    end

    context "when the payload is malformed JSON" do
      it "returns 400" do
        post "/api/v1/webhooks/openrouter_traces/#{webhook_token}",
             params: "not-valid-json{{{",
             headers: { "Content-Type" => "application/json" }

        expect(response).to have_http_status(:bad_request)
      end
    end

    context "when the connector is inactive" do
      before { connector.update!(is_active: false) }

      it "returns 404 without enqueuing a job" do
        expect(OpenrouterTraceJob).not_to receive(:perform_async)

        post_trace

        expect(response).to have_http_status(:not_found)
      end
    end

    context "when the token belongs to a non-openrouter connector" do
      it "returns 404 without enqueuing a job" do
        other = create(:organization_connector, organization: create(:organization),
                       connector_type: "openrouter", is_active: true, webhook_active: true)
        other.update_columns(connector_type: "github")
        expect(OpenrouterTraceJob).not_to receive(:perform_async)

        post_trace(token: other.webhook_token)

        expect(response).to have_http_status(:not_found)
      end
    end
  end
end
