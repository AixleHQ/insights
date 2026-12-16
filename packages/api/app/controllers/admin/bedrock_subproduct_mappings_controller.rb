# frozen_string_literal: true

module Admin
  class BedrockSubproductMappingsController < ApplicationController
    private

    def dashboard_class
      BedrockSubproductMappingDashboard
    end

    def resource_class
      BedrockSubproductMapping
    end

    def resource_name
      "bedrock_subproduct_mapping"
    end

    def scoped_resource
      resource_class.includes(:organization_connector, :project).order(created_at: :desc)
    end
  end
end
