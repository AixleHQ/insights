# frozen_string_literal: true

require "administrate/base_dashboard"

class FlowDeploymentDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::String,
    name: Field::String,
    kind: Field::Select.with_options(searchable: false, collection: FlowDeployment::KINDS),
    disabled_at: Field::DateTime,
    last_claim_at: Field::DateTime,
    previous_secret_expires_at: Field::DateTime,
    created_at: Field::DateTime,
    updated_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    id
    name
    kind
    disabled_at
    last_claim_at
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    name
    kind
    disabled_at
    last_claim_at
    previous_secret_expires_at
    created_at
    updated_at
  ].freeze

  FORM_ATTRIBUTES = %i[
    name
    kind
  ].freeze

  COLLECTION_FILTERS = {}.freeze

  def display_resource(deployment)
    deployment.name
  end
end
