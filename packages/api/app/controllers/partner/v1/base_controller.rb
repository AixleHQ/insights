# frozen_string_literal: true

module Partner
  module V1
    class BaseController < ActionController::API
      include ActionPolicy::Controller

      wrap_parameters false

      authorize :user, through: -> { nil }
      authorize :organization, through: -> { nil }

      rescue_from ActionPolicy::Unauthorized do
        render json: { error: "Forbidden" }, status: :forbidden
      end

      rescue_from ActionDispatch::Http::Parameters::ParseError do
        render json: { error: "invalid_request" }, status: :unprocessable_content
      end
    end
  end
end
