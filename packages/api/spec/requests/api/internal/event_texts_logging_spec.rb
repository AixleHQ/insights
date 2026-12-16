# frozen_string_literal: true

require "rails_helper"

# FLOW-fix: the Temporal worker posts captured prompt text here; the request log must not show it.
RSpec.describe "POST /api/internal/event_texts logging", type: :request do
  let(:log) { StringIO.new }

  around do |example|
    ENV["INTERNAL_API_KEY"] = "test-internal-key"
    original = ActionController::Base.logger
    ActionController::Base.logger = ActiveSupport::Logger.new(log)
    example.run
  ensure
    ActionController::Base.logger = original
    ENV.delete("INTERNAL_API_KEY")
  end

  it "logs the request without the prompt or reply text" do
    post "/api/internal/event_texts",
         params: { event_text: { tool_event_id: SecureRandom.uuid, occurred_at: Time.current.iso8601,
                                 user_text: "CANARY-prompt deploy with AKIAEXAMPLE", assistant_text: "CANARY-reply" } }.to_json,
         headers: { "Content-Type" => "application/json", "Authorization" => "Bearer test-internal-key" }

    expect(log.string).to include("Parameters:")
    expect(log.string).not_to include("CANARY")
  end
end
