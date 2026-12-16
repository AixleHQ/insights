# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AttributionJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }

  before do
    create(:organization_membership, user: user, organization: organization)
  end

  describe '#perform' do
    it 'processes all organizations when no ID provided' do
      allow(Ai::CorrelationService).to receive(:correlate_unattributed)
        .and_return({ correlated: 5, failed: 2 })

      stats = described_class.new.perform

      expect(stats[:organizations_processed]).to be >= 1
      expect(Ai::CorrelationService).to have_received(:correlate_unattributed)
        .at_least(:once)
    end

    it 'processes specific organization when ID provided' do
      expect(Ai::CorrelationService).to receive(:correlate_unattributed)
        .with(organization: organization, batch_size: 1000, min_confidence: 0.7)
        .and_return({ correlated: 3, failed: 1 })

      stats = described_class.new.perform(organization.id)

      expect(stats[:organizations_processed]).to eq(1)
      expect(stats[:events_attributed]).to eq(3)
    end

    it 'respects custom batch size' do
      expect(Ai::CorrelationService).to receive(:correlate_unattributed)
        .with(organization: organization, batch_size: 500, min_confidence: 0.7)
        .and_return({ correlated: 0, failed: 0 })

      described_class.new.perform(organization.id, { 'batch_size' => 500 })
    end

    it 'widens the window to provider_sync events for the daily billing pass (AIX-830)' do
      freeze_time do
        expect(Ai::CorrelationService).to receive(:correlate_unattributed)
          .with(organization: organization, batch_size: 1000, min_confidence: 0.7,
                since: 90.days.ago, ingest_channel: 'provider_sync')
          .and_return({ correlated: 0, failed: 0 })

        described_class.new.perform(organization.id, { 'lookback_days' => 90, 'ingest_channel' => 'provider_sync' })
      end
    end

    it 'attributes a months-old billing event once its owner is a member (AIX-830)' do
      event = create(:tool_event, organization: organization, user: nil, tool_name: 'anthropic_api',
                     ingest_channel: 'provider_sync', occurred_at: 40.days.ago,
                     metadata: { 'email' => user.email })

      described_class.new.perform(organization.id, { 'lookback_days' => 90, 'ingest_channel' => 'provider_sync' })

      expect(event.reload.user_id).to eq(user.id)
    end

    it 'uses org-level min_attribution_confidence when set' do
      OrganizationSetting.set(organization, 'min_attribution_confidence', '0.85')

      expect(Ai::CorrelationService).to receive(:correlate_unattributed)
        .with(organization: organization, batch_size: 1000, min_confidence: 0.85)
        .and_return({ correlated: 0, failed: 0 })

      described_class.new.perform(organization.id)
    end

    it 'skips an organization whose previous run still holds the lock' do
      allow(Ai::CorrelationService).to receive(:correlate_unattributed)
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      other = PG.connect(host: config[:host], port: config[:port], dbname: config[:database],
                         user: config[:username], password: config[:password])
      begin
        other.exec_params("SELECT pg_advisory_lock(hashtextextended($1, 0))", [ "attribution_job:#{organization.id}" ])

        stats = described_class.new.perform(organization.id)

        expect(Ai::CorrelationService).not_to have_received(:correlate_unattributed)
        expect(stats[:events_attributed]).to eq(0)
      ensure
        other.close
      end
    end

    it 'records when the run started and finished, with its result' do
      allow(Ai::CorrelationService).to receive(:correlate_unattributed)
        .and_return({ correlated: 2, failed: 1, projects_correlated: 1 })

      described_class.new.perform(organization.id)

      organization.reload
      expect(organization.attribution_started_at).to be_present
      expect(organization.attribution_finished_at).to be >= organization.attribution_started_at
      expect(organization.attribution_last_result)
        .to eq('correlated' => 2, 'failed' => 1, 'projects_correlated' => 1, 'error' => nil)
    end

    it 'records a failed run by error class, without the message' do
      allow(Ai::CorrelationService).to receive(:correlate_unattributed).and_raise(ActiveRecord::StatementInvalid, 'secret sql')

      stats = described_class.new.perform(organization.id)

      expect(stats[:errors].size).to eq(1)
      expect(organization.reload.attribution_last_result).to include('error' => 'ActiveRecord::StatementInvalid')
      expect(organization.attribution_finished_at).to be_present
    end

    it 'leaves the run timestamps alone when the organization was skipped because it is locked' do
      allow(Ai::CorrelationService).to receive(:correlate_unattributed)
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      other = PG.connect(host: config[:host], port: config[:port], dbname: config[:database],
                         user: config[:username], password: config[:password])
      begin
        other.exec_params("SELECT pg_advisory_lock(hashtextextended($1, 0))", [ "attribution_job:#{organization.id}" ])

        described_class.new.perform(organization.id)

        expect(organization.reload.attribution_started_at).to be_nil
      ensure
        other.close
      end
    end

    it 'releases the lock after a run so the next one proceeds' do
      allow(Ai::CorrelationService).to receive(:correlate_unattributed).and_return({ correlated: 0, failed: 0 })

      2.times { described_class.new.perform(organization.id) }

      expect(Ai::CorrelationService).to have_received(:correlate_unattributed).twice
    end
  end
end
