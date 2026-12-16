# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Health", type: :request do
  describe "GET /health/db (FLOW-356)" do
    it "answers 200 when a query runs" do
      get "/health/db"

      expect(response).to have_http_status(:ok)
      expect(json_response[:status]).to eq("ok")
    end

    it "answers 503 when the database cannot answer, naming only the error class" do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::ConnectionNotEstablished, "connection to server at 10.0.0.1 failed")

      get "/health/db"

      expect(response).to have_http_status(:service_unavailable)
      expect(json_response).to eq(status: "unavailable", error: "ActiveRecord::ConnectionNotEstablished")
      expect(response.body).not_to include("10.0.0.1")
    end

    it "needs no token" do
      get "/health/db"

      expect(response).not_to have_http_status(:unauthorized)
    end
  end
end
