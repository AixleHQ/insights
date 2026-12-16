# frozen_string_literal: true

require "administrate/base_dashboard"

class BedrockSubproductMappingDashboard < Administrate::BaseDashboard
  ATTRIBUTE_TYPES = {
    id: Field::String,
    organization_connector: Field::BelongsTo.with_options(
      scope: -> { OrganizationConnector.by_type("bedrock") }
    ),
    project: Field::BelongsTo.with_options(
      searchable: true,
      searchable_fields: [ "name" ]
    ),
    subproduct: Field::Select.with_options(searchable: false, collection: BedrockSubproductMapping::SUBPRODUCTS),
    created_at: Field::DateTime,
    updated_at: Field::DateTime
  }.freeze

  COLLECTION_ATTRIBUTES = %i[
    id
    organization_connector
    project
    subproduct
    created_at
  ].freeze

  SHOW_PAGE_ATTRIBUTES = %i[
    id
    organization_connector
    project
    subproduct
    created_at
    updated_at
  ].freeze

  FORM_ATTRIBUTES = %i[
    organization_connector
    project
    subproduct
  ].freeze

  def display_resource(mapping)
    "#{mapping.subproduct} → #{mapping.project&.name}"
  end
end
