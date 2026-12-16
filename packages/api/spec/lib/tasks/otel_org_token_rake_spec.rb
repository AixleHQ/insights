# frozen_string_literal: true

require 'rails_helper'
require 'rake'

RSpec.describe 'otel:org_tokens rake tasks' do
  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('otel:org_tokens:disable')
  end

  let(:org_a) { create(:organization) }
  let(:org_b) { create(:organization) }
  let!(:connector_a) { create(:organization_connector, :otel, organization: org_a) }
  let!(:connector_b) { create(:organization_connector, :otel, organization: org_b) }

  def run(name, *args)
    task = Rake::Task["otel:org_tokens:#{name}"]
    task.reenable
    task.invoke(*args)
  end

  it 'disables one organization and writes an audit row' do
    expect { run(:disable, org_a.id) }.to output(/connectors_changed=1/).to_stdout

    expect(connector_a.reload.status).to eq('disconnected')
    expect(connector_b.reload.status).to eq('connected')
    log = OrganizationAuditLog.where(organization: org_a, action: 'connector.disable').last
    expect(log.tracked_changes).to include('source' => 'rake')
  end

  it 'disables all organizations and is idempotent' do
    expect { run(:disable, 'all') }.to output(/connectors_changed=2/).to_stdout
    expect { run(:disable, 'all') }.to output(/connectors_changed=0/).to_stdout

    expect(OrganizationAuditLog.where(action: 'connector.disable').count).to eq(2)
  end

  it 're-enables after switch-off' do
    run(:disable, 'all')
    expect { run(:enable, org_a.id) }.to output(/connectors_changed=1/).to_stdout

    expect(connector_a.reload).to be_is_active
    expect(connector_b.reload.status).to eq('disconnected')
    expect(OrganizationAuditLog.where(action: 'connector.enable').count).to eq(1)
  end

  it 'refuses a blank target' do
    expect { run(:disable) }.to raise_error(ArgumentError)
  end
end
