# frozen_string_literal: true

class BedrockSubproductMapping < ApplicationRecord
  SUBPRODUCTS = %w[insights plan flow ops].freeze

  belongs_to :organization_connector
  belongs_to :project

  validates :subproduct, presence: true, inclusion: { in: SUBPRODUCTS },
            uniqueness: { scope: :organization_connector_id }
end
