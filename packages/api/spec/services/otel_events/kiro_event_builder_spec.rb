# frozen_string_literal: true

require "rails_helper"

RSpec.describe OtelEvents::KiroEventBuilder do
  subject(:builder) { described_class.new(resource_attributes: resource_attributes) }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:project_id) { SecureRandom.uuid }

  let(:fixture) { JSON.parse(Rails.root.join("spec/fixtures/otel/kiro-otlp-logs.json").read) }
  let(:resource_log) { fixture.fetch("resourceLogs").first }
  let(:resource_attributes) { described_class.flat_record_attributes(resource_log.fetch("resource")) }
  let(:records) { resource_log.fetch("scopeLogs").first.fetch("logRecords") }

  def build(event_name, credits: nil)
    candidates = records.select { |r| described_class.flat_record_attributes(r)["event.name"] == event_name }
    record = credits ? candidates.find { |r| described_class.flat_record_attributes(r)["kiro.credits"].to_s == credits.to_s } : candidates.first
    builder.call(record, organization: organization, user: user, project_id: project_id)
  end

  describe "kiro_stop" do
    subject(:params) { build("kiro_stop").fetch(:event_params) }

    it "stamps tool_name kiro as an api_request over OTLP" do
      expect(params).to include(tool_name: "kiro", event_type: "api_request", ingest_channel: "otlp",
                                organization_id: organization.id, user_id: user.id, project_id: project_id)
    end

    it "carries model and duration but no token counts" do
      expect(params).to include(model: "auto", duration_ms: 4398)
      expect(params.keys).not_to include(:tokens_in, :tokens_out)
    end

    it "estimates cost from credits at the included-credit rate" do
      expect(params[:cost_usd]).to eq(0.0016)
      expect(described_class::USD_PER_INCLUDED_CREDIT).to eq(0.02)
    end

    it "coerces string credits and rounds to 6 dp" do
      expect(build("kiro_stop", credits: "1.5").fetch(:event_params)[:cost_usd]).to eq(0.03)
    end

    it "prices zero credits at 0.0 and omits cost when credits are absent" do
      record = records.find { |r| described_class.flat_record_attributes(r)["event.name"] == "kiro_stop" }.deep_dup
      record["attributes"].find { |a| a["key"] == "kiro.credits" }["value"] = { "doubleValue" => 0 }
      expect(builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params][:cost_usd]).to eq(0.0)

      record["attributes"].reject! { |a| a["key"] == "kiro.credits" }
      expect(builder.call(record, organization: organization, user: user, project_id: project_id)[:event_params]).not_to include(:cost_usd)
    end

    it "keeps credits and session id in metadata" do
      expect(params[:metadata]).to include("kiro.credits" => 0.08, "kiro.session_id" => "37e226d6-436d-406d-9889-cb66b0f9730d",
                                           "otel_event_name" => "kiro_stop")
    end
  end

  describe "kiro_assistant_response" do
    subject(:result) { build("kiro_assistant_response") }

    it "maps to an assistant_response, with the text kept out of metadata" do
      expect(result[:event_params]).to include(tool_name: "kiro", event_type: "assistant_response")
      expect(result[:event_params]).not_to include(:cost_usd)
      expect(result[:event_params][:metadata]).not_to include("assistant_text", "response")
      expect(result[:attrs]["assistant_text"]).to eq("pong")
    end
  end

  describe "kiro_user_prompt" do
    subject(:params) { build("kiro_user_prompt").fetch(:event_params) }

    it "maps to a user_prompt without cost and keeps prompt text out of metadata" do
      expect(params).to include(tool_name: "kiro", event_type: "user_prompt")
      expect(params).not_to include(:cost_usd)
      expect(params[:metadata]).not_to include("prompt_text", "prompt")
    end
  end
end
