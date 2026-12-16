# frozen_string_literal: true

class AddAixleFlowConnectorIndex < ActiveRecord::Migration[8.1]
  SINGLE_INSTANCE_EXCLUDED = %w[github gitlab bitbucket jira linear openrouter openai].freeze

  def up
    replace_single_instance_index(SINGLE_INSTANCE_EXCLUDED + %w[aixle_flow])

    execute <<~SQL
      CREATE UNIQUE INDEX idx_org_connectors_aixle_flow_company
      ON public.organization_connectors ((config ->> 'flow_deployment_id'), (config ->> 'flow_company_id'))
      WHERE connector_type = 'aixle_flow' AND status <> 'disconnected'
    SQL
  end

  def down
    execute "DROP INDEX IF EXISTS public.idx_org_connectors_aixle_flow_company"
    replace_single_instance_index(SINGLE_INSTANCE_EXCLUDED)
  end

  private

  def replace_single_instance_index(excluded_types)
    list = excluded_types.map { |type| "'#{type}'" }.join(", ")

    execute "DROP INDEX IF EXISTS public.idx_org_connectors_single_instance"
    execute <<~SQL
      CREATE UNIQUE INDEX idx_org_connectors_single_instance
      ON public.organization_connectors (organization_id, connector_type)
      WHERE connector_type NOT IN (#{list})
    SQL
  end
end
