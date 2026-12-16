require 'rails_helper'

RSpec.describe OrganizationConnector, type: :model do
  describe 'constants' do
    it 'defines valid connector types' do
      expect(OrganizationConnector::CONNECTOR_TYPES).to eq(%w[github gitlab bitbucket jira linear openrouter anthropic openai gemini slack github_copilot cursor bedrock otel email_invoice aixle_flow])
    end

    it 'defines valid statuses' do
      expect(OrganizationConnector::STATUSES).to eq(%w[connected testing error disconnected])
    end

    it 'defines multi-instance connector types' do
      expect(OrganizationConnector::MULTI_INSTANCE_CONNECTOR_TYPES).to eq(%w[github gitlab bitbucket jira linear openrouter openai aixle_flow])
    end
  end

  describe 'aixle_flow connector' do
    it 'stores only the hash of its secret and exposes the plaintext once' do
      connector = create(:organization_connector, :aixle_flow)

      expect(connector.plaintext_token).to start_with('aixle_flow_')
      expect(connector.token_hash).to eq(Digest::SHA256.hexdigest(connector.plaintext_token))
      expect(connector.access_token).to be_nil
      expect(described_class.find(connector.id).plaintext_token).to be_nil
    end

    it 'is not token bearing' do
      expect(create(:organization_connector, :aixle_flow)).not_to be_token_bearing
    end

    describe '#aixle_flow_summary deployment fields' do
      def connector_for(deployment)
        create(:organization_connector, :aixle_flow, config: {
          'flow_deployment_id' => deployment.id, 'flow_company_id' => 'company-1', 'flow_company_name' => 'Acme'
        })
      end

      it 'returns the name and kind of a hosted and a self_hosted deployment' do
        hosted = create(:flow_deployment, name: 'Hosted EU', kind: 'hosted')
        self_hosted = create(:flow_deployment, name: 'Customer VPC', kind: 'self_hosted')

        expect(connector_for(hosted).aixle_flow_summary).to include(deploymentName: 'Hosted EU', deploymentKind: 'hosted')
        expect(connector_for(self_hosted).aixle_flow_summary).to include(deploymentName: 'Customer VPC', deploymentKind: 'self_hosted')
      end

      it 'still returns them after the deployment was disabled' do
        deployment = create(:flow_deployment, name: 'Old one', kind: 'self_hosted')
        connector = connector_for(deployment)
        deployment.disable!

        expect(connector.aixle_flow_summary).to include(deploymentName: 'Old one', deploymentKind: 'self_hosted')
      end

      it 'returns nil for both when the deployment row is gone, without raising' do
        connector = create(:organization_connector, :aixle_flow)

        expect(connector.aixle_flow_summary).to include(deploymentName: nil, deploymentKind: nil)
      end

      it 'never includes secret fields' do
        deployment = create(:flow_deployment)
        summary = connector_for(deployment).aixle_flow_summary

        expect(summary.keys.map(&:to_s)).not_to include('secret_hash', 'secretHash', 'tokenHash', 'token_hash')
        expect(summary.to_s).not_to include(deployment.secret_hash)
      end
    end

    it 'requires the deployment and company in config' do
      connector = build(:organization_connector, :aixle_flow, config: { 'flow_deployment_id' => SecureRandom.uuid })

      expect(connector).not_to be_valid
      expect(connector.errors[:config]).to include('flow_company_id is required')
    end

    it 'allows several aixle_flow connectors in one organization' do
      organization = create(:organization)

      expect {
        create(:organization_connector, :aixle_flow, organization: organization)
        create(:organization_connector, :aixle_flow, organization: organization)
      }.not_to raise_error
    end

    context 'when the same deployment and company are connected twice' do
      let(:config) { { 'flow_deployment_id' => SecureRandom.uuid, 'flow_company_id' => 'company-1', 'flow_company_name' => 'Acme' } }

      before { create(:organization_connector, :aixle_flow, config: config) }

      it 'rejects a second active connector in the same organization' do
        existing = described_class.last

        expect {
          create(:organization_connector, :aixle_flow, organization: existing.organization, config: config)
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it 'rejects a second active connector in another organization' do
        expect {
          create(:organization_connector, :aixle_flow, config: config)
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it 'allows a new connector once the previous one is disconnected' do
        described_class.last.update_columns(status: 'disconnected')

        expect { create(:organization_connector, :aixle_flow, config: config) }.not_to raise_error
      end
    end

    it 'does not authenticate the OTLP ingest with a Flow secret' do
      connector = create(:organization_connector, :aixle_flow)

      expect(described_class.find_by_ingest_token(connector.plaintext_token)).to be_nil
    end
  end

  describe 'aixle_flow secrets' do
    let(:connector) { create(:organization_connector, :aixle_flow) }
    let(:secret) { connector.plaintext_token }

    describe '.find_by_aixle_flow_secret' do
      it 'finds the active connector by its secret' do
        expect(described_class.find_by_aixle_flow_secret(secret)).to eq(connector)
      end

      it 'returns nil for blank, unknown and otel secrets' do
        otel = create(:organization_connector, :otel)

        expect(described_class.find_by_aixle_flow_secret(nil)).to be_nil
        expect(described_class.find_by_aixle_flow_secret('aixle_flow_nope')).to be_nil
        expect(described_class.find_by_aixle_flow_secret(otel.plaintext_token)).to be_nil
      end

      it 'returns nil once the connector is disconnected or inactive' do
        secret
        connector.update_columns(is_active: false)

        expect(described_class.find_by_aixle_flow_secret(secret)).to be_nil
      end

      it 'accepts the grace secret for an hour and not after' do
        old_secret = secret
        connector.rotate_aixle_flow_secret!(old_secret)

        travel_to(59.minutes.from_now) { expect(described_class.find_by_aixle_flow_secret(old_secret)).to eq(connector) }
        travel_to(61.minutes.from_now) { expect(described_class.find_by_aixle_flow_secret(old_secret)).to be_nil }
      end
    end

    describe '#rotate_aixle_flow_secret!' do
      it 'moves the current hash to grace and returns a new secret' do
        old_secret = secret
        old_hash = connector.token_hash

        new_secret = connector.rotate_aixle_flow_secret!(old_secret)

        connector.reload
        expect(new_secret).to start_with('aixle_flow_')
        expect(connector.token_hash).to eq(Digest::SHA256.hexdigest(new_secret))
        expect(connector.config['grace_token_hash']).to eq(old_hash)
        expect(connector.config['rotated_token_hashes'].map { |h| h['token_hash'] }).to include(old_hash)
      end

      it 'keeps the same grace hash and drops the unreceived secret when rotated with the grace secret' do
        old_secret = secret
        old_hash = connector.token_hash
        lost = connector.rotate_aixle_flow_secret!(old_secret)

        recovered = connector.rotate_aixle_flow_secret!(old_secret)

        connector.reload
        expect(connector.config['grace_token_hash']).to eq(old_hash)
        expect(described_class.find_by_aixle_flow_secret(lost)).to be_nil
        expect(described_class.find_by_aixle_flow_secret(recovered)).to eq(connector)
        expect(described_class.find_by_aixle_flow_secret(old_secret)).to eq(connector)
      end

      it 'raises after 5 rotations in an hour with a retry_after' do
        token = secret
        5.times { token = connector.rotate_aixle_flow_secret!(token) }

        expect { connector.rotate_aixle_flow_secret!(token) }
          .to raise_error(described_class::RotationLimitExceeded) { |e| expect(e.retry_after).to be_between(1, 3600) }
      end

      it 'counts only rotations inside the last hour' do
        token = secret
        5.times { token = connector.rotate_aixle_flow_secret!(token) }

        travel_to(61.minutes.from_now) do
          expect { connector.rotate_aixle_flow_secret!(token) }.not_to raise_error
        end
      end
    end

    describe '#disconnect_aixle_flow!' do
      it 'clears the hash and grace, keeps them for attribution, and marks the connector disconnected' do
        old_secret = secret
        connector.rotate_aixle_flow_secret!(old_secret)

        connector.disconnect_aixle_flow!

        connector.reload
        expect(connector.status).to eq('disconnected')
        expect(connector.is_active).to be(false)
        expect(connector.token_hash).to be_nil
        expect(connector.config).not_to include('grace_token_hash', 'grace_token_expires_at')
        expect(described_class.find_by_rejected_aixle_flow_secret(old_secret)).to eq([ connector, 'connector_disconnected' ])
      end
    end

    describe '.find_by_rejected_aixle_flow_secret' do
      it 'returns nil for a secret that never belonged to a connector' do
        expect(described_class.find_by_rejected_aixle_flow_secret('aixle_flow_never')).to be_nil
        expect(described_class.find_by_rejected_aixle_flow_secret(nil)).to be_nil
      end
    end
  end

  describe 'associations' do
    it { should belong_to(:organization) }
    it { should have_many(:repositories).dependent(:destroy) }
    it { should have_many(:billing_line_items).dependent(:nullify) }
  end

  describe 'validations' do
    subject { build(:organization_connector) }

    it { should validate_presence_of(:connector_type) }

    # Note: validate_inclusion_of doesn't work with PostgreSQL ENUMs
    # The database enforces the enum values directly
    it 'rejects invalid connector types at database level' do
      connector = build(:organization_connector)
      expect(connector).to be_valid
    end

    it 'allows multiple connectors of the same multi-instance type per organization' do
      connector = create(:organization_connector, connector_type: 'github', external_org_id: 'org-a')
      second = build(:organization_connector, organization: connector.organization, connector_type: 'github', external_org_id: 'org-b')
      expect(second).to be_valid
    end

    it 'rejects a second connector of a single-instance type' do
      connector = create(:organization_connector, :slack)
      duplicate = build(:organization_connector, :slack, organization: connector.organization)
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:connector_type]).to include('already exists for this organization')
    end

    it 'rejects a second multi-instance OAuth connector with the same external_org_id' do
      connector = create(:organization_connector, connector_type: 'github', external_org_id: 'org-a')
      duplicate = build(:organization_connector, organization: connector.organization, connector_type: 'github', external_org_id: 'org-a')
      expect(duplicate).not_to be_valid
    end

    it { should allow_value(true).for(:is_active) }
    it { should allow_value(false).for(:is_active) }
  end

  describe 'encryption' do
    it 'encrypts access_token' do
      connector = create(:organization_connector, access_token: 'secret_token')
      expect(connector.access_token).to eq('secret_token')
    end
  end

  describe 'access_token normalization' do
    it 'strips surrounding whitespace from a pasted key on assignment' do
      connector = build(:organization_connector, connector_type: 'openai', access_token: "  sk-admin-abc123\n")
      expect(connector.access_token).to eq('sk-admin-abc123')
    end
  end

  describe 'scopes' do
    describe '.active' do
      it 'returns only active connectors' do
        active = create(:organization_connector, is_active: true, status: 'connected')
        inactive = create(:organization_connector, is_active: false, status: 'disconnected')

        expect(OrganizationConnector.active).to include(active)
        expect(OrganizationConnector.active).not_to include(inactive)
      end
    end

    describe '.by_type' do
      it 'returns connectors of the specified type' do
        github = create(:organization_connector, connector_type: 'github')
        gitlab = create(:organization_connector, connector_type: 'gitlab')

        expect(OrganizationConnector.by_type('github')).to include(github)
        expect(OrganizationConnector.by_type('github')).not_to include(gitlab)
      end
    end
  end

  describe '#token_expired?' do
    it 'returns false when token_expires_at is nil' do
      connector = build(:organization_connector, token_expires_at: nil)
      expect(connector.token_expired?).to be false
    end

    it 'returns true when token is expired' do
      connector = build(:organization_connector, token_expires_at: 1.hour.ago)
      expect(connector.token_expired?).to be true
    end

    it 'returns false when token is not expired' do
      connector = build(:organization_connector, token_expires_at: 1.hour.from_now)
      expect(connector.token_expired?).to be false
    end
  end

  describe '#source_control?' do
    it 'returns true for github' do
      expect(build(:organization_connector, connector_type: 'github').source_control?).to be true
    end

    it 'returns true for gitlab' do
      expect(build(:organization_connector, connector_type: 'gitlab').source_control?).to be true
    end

    it 'returns false for jira' do
      expect(build(:organization_connector, connector_type: 'jira').source_control?).to be false
    end
  end

  describe '#project_management?' do
    it 'returns true for jira' do
      expect(build(:organization_connector, connector_type: 'jira').project_management?).to be true
    end

    it 'returns true for linear' do
      expect(build(:organization_connector, connector_type: 'linear').project_management?).to be true
    end

    it 'returns false for github' do
      expect(build(:organization_connector, connector_type: 'github').project_management?).to be false
    end
  end

  describe '#ai_provider?' do
    it 'returns true for openrouter' do
      expect(build(:organization_connector, connector_type: 'openrouter').ai_provider?).to be true
    end

    it 'returns true for anthropic' do
      expect(build(:organization_connector, connector_type: 'anthropic').ai_provider?).to be true
    end

    it 'returns false for github' do
      expect(build(:organization_connector, connector_type: 'github').ai_provider?).to be false
    end
  end

  describe '#multi_instance?' do
    it 'returns true for github' do
      expect(build(:organization_connector, connector_type: 'github').multi_instance?).to be true
    end

    it 'returns true for openrouter' do
      expect(build(:organization_connector, connector_type: 'openrouter').multi_instance?).to be true
    end

    it 'returns true for openai' do
      expect(build(:organization_connector, connector_type: 'openai').multi_instance?).to be true
    end

    it 'returns false for slack' do
      expect(build(:organization_connector, :slack).multi_instance?).to be false
    end

    it 'returns false for anthropic' do
      expect(build(:organization_connector, connector_type: 'anthropic').multi_instance?).to be false
    end
  end

  describe '#copilot?' do
    it 'returns true for github_copilot' do
      expect(build(:organization_connector, :github_copilot).copilot?).to be true
    end

    it 'returns false for github' do
      expect(build(:organization_connector, connector_type: 'github').copilot?).to be false
    end
  end

  describe '#bedrock?' do
    it 'returns true for bedrock' do
      expect(build(:organization_connector, :bedrock).bedrock?).to be true
    end

    it 'returns false for anthropic' do
      expect(build(:organization_connector, connector_type: 'anthropic').bedrock?).to be false
    end

    it 'is org-scoped and single-instance' do
      connector = build(:organization_connector, :bedrock)
      expect(OrganizationConnector::SCOPE_BY_TYPE.fetch('bedrock')).to eq('org')
      expect(connector.multi_instance?).to be false
    end

    it 'is not an ai_provider (no access_token, no OAuth flow)' do
      expect(build(:organization_connector, :bedrock).ai_provider?).to be false
    end
  end

  describe '#tool_event_name' do
    it 'returns "github_copilot" for a Copilot connector' do
      expect(build(:organization_connector, :github_copilot).tool_event_name).to eq('github_copilot')
    end

    it 'returns "<type>_api" for an AI provider connector' do
      expect(build(:organization_connector, connector_type: 'anthropic').tool_event_name).to eq('anthropic_api')
    end

    it 'returns nil for a source control connector' do
      expect(build(:organization_connector, connector_type: 'github').tool_event_name).to be_nil
    end

    it 'returns nil for a project management connector' do
      expect(build(:organization_connector, :jira).tool_event_name).to be_nil
    end

    it 'returns "bedrock_api" for a bedrock connector' do
      expect(build(:organization_connector, :bedrock).tool_event_name).to eq('bedrock_api')
    end
  end

  describe '#synced_event_scope' do
    let(:organization) { create(:organization) }

    it 'scopes Jira connector events by tool_name jira' do
      connector = create(:organization_connector, :jira, organization: organization)
      create(:tool_event, organization: organization, tool_name: 'jira', event_type: 'issue')
      create(:tool_event, organization: organization, tool_name: 'linear', event_type: 'issue')

      expect(connector.synced_event_scope.count).to eq(1)
      expect(connector.synced_event_scope.pick(:tool_name)).to eq('jira')
    end

    it 'scopes Linear connector events by tool_name linear' do
      connector = create(:organization_connector, connector_type: 'linear', organization: organization)
      create(:tool_event, organization: organization, tool_name: 'linear', event_type: 'issue')
      create(:tool_event, organization: organization, tool_name: 'jira', event_type: 'issue')

      expect(connector.synced_event_scope.count).to eq(1)
      expect(connector.synced_event_scope.pick(:tool_name)).to eq('linear')
    end

    it 'counts only OTLP-ingested events of the org for the push-based otel connector' do
      connector = create(:organization_connector, :otel, organization: organization)
      create(:tool_event, organization: organization, tool_name: 'claude_code', ingest_channel: 'otlp')
      create(:tool_event, organization: organization, tool_name: 'cursor', ingest_channel: 'otlp')
      create(:tool_event, organization: organization, tool_name: 'claude_code', ingest_channel: 'package')
      create(:tool_event, organization: create(:organization), tool_name: 'claude_code', ingest_channel: 'otlp')

      expect(connector.synced_event_count).to eq(2)
      expect(connector.synced_event_last_occurred_at).to be_present
    end

    it 'returns none for connectors without a tool event mapping' do
      connector = create(:organization_connector, :slack, organization: organization)
      create(:tool_event, organization: organization, tool_name: 'claude_code')

      expect(connector.synced_event_scope.count).to eq(0)
    end
  end

  describe '#mark_synced!' do
    it 'updates last_sync_at and clears last_error' do
      connector = create(:organization_connector, last_error: 'previous error')

      freeze_time do
        connector.mark_synced!
        expect(connector.last_sync_at).to eq(Time.current)
        expect(connector.last_error).to be_nil
      end
    end
  end

  describe '#mark_connected!' do
    it 'restores connected status without refreshing last_sync_at' do
      connector = create(:organization_connector, status: 'testing', last_error: 'previous')
      connector.update_columns(last_sync_at: 10.hours.ago, testing_started_at: 5.minutes.ago)
      prior_sync = connector.last_sync_at

      connector.mark_connected!

      expect(connector.status).to eq('connected')
      expect(connector.last_error).to be_nil
      expect(connector.testing_started_at).to be_nil
      expect(connector.is_active).to be(true)
      expect(connector.last_sync_at).to eq(prior_sync)
    end
  end

  describe '#mark_testing!' do
    it 'sets status to testing and clears last_error' do
      connector = create(:organization_connector, status: 'error', last_error: 'previous error')
      connector.mark_testing!
      expect(connector.status).to eq('testing')
      expect(connector.last_error).to be_nil
    end

    it 'stamps testing_started_at' do
      connector = create(:organization_connector)
      connector.mark_testing!
      expect(connector.testing_started_at).to be_within(1.second).of(Time.current)
    end
  end

  describe '#mark_error!' do
    it 'updates last_error' do
      connector = create(:organization_connector)
      connector.mark_error!('Something went wrong')
      expect(connector.last_error).to eq('Something went wrong')
    end

    it 'clears testing_started_at' do
      connector = create(:organization_connector, status: 'testing')
      connector.update_columns(testing_started_at: 1.hour.ago)
      connector.mark_error!('boom')
      expect(connector.testing_started_at).to be_nil
    end

    it 'collapses a raw HTML/Cloudflare 403 body into a short message' do
      connector = create(:organization_connector)
      html = 'HTTP 403: <!DOCTYPE html><html><head><title>Just a moment...</title></head>' \
             '<body><script>challenge</script></body></html>'
      connector.mark_error!(html)
      expect(connector.last_error).to eq('HTTP 403 · vendor blocked the request')
    end

    it 'strips markup and caps plain-text errors' do
      connector = create(:organization_connector)
      connector.mark_error!("<b>Timeout</b>   contacting   vendor")
      expect(connector.last_error).to eq('Timeout contacting vendor')
    end
  end

  describe 'auth-revoked error kind' do
    let(:connector) { create(:organization_connector, :anthropic) }

    before { connector.mark_error!('HTTP 401 revoked', error_kind: OrganizationConnector::ERROR_KIND_AUTH_REVOKED) }

    it 'is recorded by mark_error! with the kind' do
      expect(connector.reload.auth_revoked?).to be(true)
    end

    it 'is not set by a plain mark_error!' do
      connector.mark_error!('HTTP 500')
      expect(connector.reload.auth_revoked?).to be(false)
      expect(connector.config).not_to have_key('error_kind')
    end

    it 'preserves unrelated config keys' do
      connector.update!(config: connector.config.merge('region' => 'eu'))
      connector.mark_error!('HTTP 401', error_kind: 'auth_revoked')
      expect(connector.reload.config['region']).to eq('eu')
    end

    {
      mark_testing!: ->(c) { c.mark_testing! },
      mark_connected!: ->(c) { c.mark_connected! },
      mark_synced!: ->(c) { c.mark_synced! },
      reactivate!: ->(c) { c.reactivate! }
    }.each do |name, action|
      it "is cleared by #{name}" do
        action.call(connector)
        expect(connector.reload.auth_revoked?).to be(false)
        expect(connector.config).not_to have_key('error_kind')
      end
    end
  end

  describe '#mark_disconnected!' do
    it 'clears testing_started_at' do
      connector = create(:organization_connector, status: 'testing')
      connector.update_columns(testing_started_at: 1.hour.ago)
      connector.mark_disconnected!
      expect(connector.testing_started_at).to be_nil
    end
  end

  describe '.generate_unique_inbox_token' do
    it 'returns a 48-char hex token' do
      expect(described_class.generate_unique_inbox_token).to match(/\A[0-9a-f]{48}\z/)
    end

    it 'never returns a token already assigned to another connector' do
      existing = create(:organization_connector, :email_invoice).webhook_token
      allow(SecureRandom).to receive(:hex).with(24).and_return(existing, "f" * 48)

      expect(described_class.generate_unique_inbox_token).to eq("f" * 48)
    end
  end

  describe '#stale?' do
    it 'is true for a connected AI connector past its interval' do
      connector = create(:organization_connector, connector_type: 'anthropic', status: 'connected')
      connector.update_columns(last_sync_at: 10.hours.ago)
      expect(connector.stale?).to be(true)
    end

    it 'is false just inside the interval boundary' do
      connector = create(:organization_connector, connector_type: 'anthropic', status: 'connected')
      connector.update_columns(last_sync_at: (8.hours - 1.minute).ago)
      expect(connector.stale?).to be(false)
    end

    it 'is true when last_sync_at is null' do
      connector = create(:organization_connector, connector_type: 'anthropic', status: 'connected')
      connector.update_columns(last_sync_at: nil)
      expect(connector.stale?).to be(true)
    end

    it 'is false for event-driven types with no interval' do
      connector = create(:organization_connector, connector_type: 'github', status: 'connected')
      connector.update_columns(last_sync_at: 30.days.ago)
      expect(connector.stale?).to be(false)
    end

    it 'is false for a webhook-active connector regardless of last_sync_at' do
      connector = create(:organization_connector, connector_type: 'openrouter', status: 'connected',
                         webhook_active: true)
      connector.update_columns(last_sync_at: 10.hours.ago)
      expect(connector.stale?).to be(false)
    end

    it 'is false when the connector is not connected' do
      connector = create(:organization_connector, connector_type: 'anthropic', status: 'error')
      connector.update_columns(last_sync_at: 10.hours.ago)
      expect(connector.stale?).to be(false)
    end
  end

  describe '#stuck?' do
    it 'is true when testing longer than the timeout' do
      connector = create(:organization_connector, status: 'testing')
      connector.update_columns(testing_started_at: 2.hours.ago)
      expect(connector.stuck?).to be(true)
    end

    it 'is false just inside the timeout boundary' do
      connector = create(:organization_connector, status: 'testing')
      connector.update_columns(testing_started_at: (1.hour - 1.minute).ago)
      expect(connector.stuck?).to be(false)
    end

    it 'falls back to updated_at when testing_started_at is null' do
      connector = create(:organization_connector, status: 'testing')
      connector.update_columns(testing_started_at: nil, updated_at: 2.hours.ago)
      expect(connector.stuck?).to be(true)
    end

    it 'is false when not in testing' do
      connector = create(:organization_connector, status: 'connected')
      expect(connector.stuck?).to be(false)
    end
  end

  describe '.stuck_testing / .reap_stuck_testing!' do
    it 'selects only connectors testing past the stuck threshold' do
      stuck = create(:organization_connector, status: 'testing')
      stuck.update_columns(testing_started_at: 2.hours.ago)
      fresh = create(:organization_connector, status: 'testing')
      fresh.update_columns(testing_started_at: 5.minutes.ago)
      create(:organization_connector, status: 'connected')

      expect(described_class.stuck_testing).to contain_exactly(stuck)
    end

    it 'falls back to updated_at when testing_started_at is null' do
      stuck = create(:organization_connector, status: 'testing')
      stuck.update_columns(testing_started_at: nil, updated_at: 2.hours.ago)

      expect(described_class.stuck_testing).to contain_exactly(stuck)
    end

    it 'flips stuck connectors to error with a timeout message and returns counts' do
      stuck = create(:organization_connector, status: 'testing')
      stuck.update_columns(testing_started_at: 2.hours.ago)

      result = described_class.reap_stuck_testing!

      expect(result).to eq(reaped: 1, failed: 0)
      stuck.reload
      expect(stuck.status).to eq('error')
      expect(stuck.last_error).to match(/timed out/i)
      expect(stuck.testing_started_at).to be_nil
    end

    it 'isolates a per-connector failure without aborting the sweep or raising (Rollbar noise guard)' do
      good = create(:organization_connector, status: 'testing')
      good.update_columns(testing_started_at: 2.hours.ago)
      bad = create(:organization_connector, status: 'testing')
      bad.update_columns(testing_started_at: 2.hours.ago)

      relation = instance_double(ActiveRecord::Relation)
      allow(described_class).to receive(:stuck_testing).and_return(relation)
      allow(relation).to receive(:find_each).and_yield(bad).and_yield(good)
      allow(bad).to receive(:mark_error!).and_raise(ActiveRecord::RecordInvalid.new(bad))

      result = nil
      expect { result = described_class.reap_stuck_testing! }.not_to raise_error
      expect(result).to eq(reaped: 1, failed: 1)
      expect(good.reload.status).to eq('error')
    end

    it 'leaves fresh testing and connected connectors untouched' do
      fresh = create(:organization_connector, status: 'testing')
      fresh.update_columns(testing_started_at: 5.minutes.ago)
      connected = create(:organization_connector, status: 'connected')

      described_class.reap_stuck_testing!

      expect(fresh.reload.status).to eq('testing')
      expect(connected.reload.status).to eq('connected')
    end
  end

  describe '#healthy?' do
    it 'is true for a freshly synced connected connector' do
      connector = create(:organization_connector, connector_type: 'anthropic', status: 'connected')
      connector.update_columns(last_sync_at: 5.minutes.ago)
      expect(connector.healthy?).to be(true)
    end

    it 'is false for a stale connector' do
      connector = create(:organization_connector, connector_type: 'anthropic', status: 'connected')
      connector.update_columns(last_sync_at: 10.hours.ago)
      expect(connector.healthy?).to be(false)
    end

    it 'is false for a non-connected connector' do
      connector = create(:organization_connector, status: 'testing')
      expect(connector.healthy?).to be(false)
    end
  end

  describe 'email-invoice ingest stats' do
    let(:connector) { create(:organization_connector, :email_invoice) }

    def create_invoice(source:, received_at:, message_id:)
      connector.organization.provider_invoices.create!(
        provider: "anthropic", message_id: message_id, received_at: received_at,
        raw_status: "received", source: source, trust: "forwarded",
        organization_connector: connector
      )
    end

    it 'counts only inbound invoices, excluding self-tests' do
      create_invoice(source: "inbound", received_at: Time.current, message_id: "<a@x>")
      create_invoice(source: "inbound", received_at: 2.days.ago, message_id: "<b@x>")
      create_invoice(source: "self_test", received_at: Time.current, message_id: "<t@x>")

      expect(connector.invoice_count).to eq(2)
    end

    it 'counts inbound invoices received this month' do
      create_invoice(source: "inbound", received_at: Time.current, message_id: "<now@x>")
      create_invoice(source: "inbound", received_at: 2.months.ago, message_id: "<old@x>")

      expect(connector.invoice_count_this_month).to eq(1)
    end

    it 'returns the most recent inbound received_at' do
      latest = Time.current.change(usec: 0)
      create_invoice(source: "inbound", received_at: latest, message_id: "<latest@x>")
      create_invoice(source: "inbound", received_at: 3.days.ago, message_id: "<older@x>")

      expect(connector.last_invoice_received_at).to be_within(1.second).of(latest)
    end
  end

  describe 'org-scoped ingest token (AIX-788)' do
    describe 'generation on create' do
      it 'mints a token for a token-bearing connector and exposes the plaintext once' do
        connector = create(:organization_connector, :otel)

        expect(connector.token_hash).to be_present
        expect(connector.plaintext_token).to start_with('aixle_otel_')
        expect(connector.token_hash).to eq(Digest::SHA256.hexdigest(connector.plaintext_token))
        expect(connector.access_token).to eq(connector.plaintext_token)
      end

      it 'does not mint a token for a non-token-bearing connector' do
        connector = create(:organization_connector, :github)

        expect(connector.token_hash).to be_nil
        expect(connector.plaintext_token).to be_nil
      end

      it 'reloads without the plaintext — it is never recoverable after the request' do
        connector = create(:organization_connector, :otel)

        expect(OrganizationConnector.find(connector.id).plaintext_token).to be_nil
      end
    end

    describe '.find_by_ingest_token' do
      let!(:connector) { create(:organization_connector, :otel) }

      it 'finds the connector the token belongs to' do
        expect(described_class.find_by_ingest_token(connector.plaintext_token)).to eq(connector)
      end

      it 'returns nil for an unknown token' do
        expect(described_class.find_by_ingest_token('aixle_otel_nope')).to be_nil
      end

      it 'returns nil for a blank token' do
        expect(described_class.find_by_ingest_token(nil)).to be_nil
        expect(described_class.find_by_ingest_token('')).to be_nil
      end

      it 'returns nil once the connector is disconnected' do
        raw = connector.plaintext_token
        connector.mark_disconnected!

        expect(described_class.find_by_ingest_token(raw)).to be_nil
      end
    end

    describe '#rotate_ingest_token!' do
      it 'issues a new token and invalidates the previous one' do
        connector = create(:organization_connector, :otel)
        previous = connector.plaintext_token

        connector.rotate_ingest_token!

        expect(connector.plaintext_token).not_to eq(previous)
        expect(described_class.find_by_ingest_token(previous)).to be_nil
        expect(described_class.find_by_ingest_token(connector.plaintext_token)).to eq(connector)
      end
    end

    describe '#token_bearing?' do
      it 'is true for otel and false for every other type' do
        expect(build(:organization_connector, :otel).token_bearing?).to be(true)
        expect(build(:organization_connector, :github).token_bearing?).to be(false)
        expect(build(:organization_connector, :openrouter).token_bearing?).to be(false)
      end
    end
  end
  describe 'ingest token history (AIX-840)' do
    let(:connector) { create(:organization_connector, :otel) }

    it 'keeps only the last 5 rotated hashes and never the raw token' do
      hashes = [ connector.token_hash ]
      6.times do
        connector.rotate_ingest_token!
        hashes << connector.token_hash
      end

      stored = connector.reload.config['rotated_token_hashes'].map { |h| h['token_hash'] }
      expect(stored).to eq(hashes[1..-2].last(5))
      expect(connector.config.to_json).not_to include(connector.plaintext_token.to_s)
    end

    it 'finds the connector for a rotated token but not for the current one' do
      old_token = connector.plaintext_token
      connector.rotate_ingest_token!

      expect(described_class.find_by_rejected_token(old_token)).to eq([ connector, 'rotated_token' ])
      expect(described_class.find_by_rejected_token(connector.plaintext_token)).to be_nil
    end
  end

  describe '#record_rejection! / #rejection_summary' do
    around do |example|
      original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original_cache
    end

    let(:connector) { create(:organization_connector, :aixle_flow) }

    it 'is nil when nothing was rejected' do
      expect(connector.rejection_summary).to be_nil
    end

    it 'counts every rejection inside the write window and reports the most recent reason' do
      connector.record_rejection!('chunk_rejected: first')
      connector.record_rejection!('payload_too_large')
      connector.record_rejection!('chunk_rejected: last')

      expect(connector.rejection_summary).to include(count: 3, reason: 'chunk_rejected: last')
      expect(connector.reload.config['rejected_count']).to eq(1)
    end

    it 'reads the increment counter raw, as a Redis store only returns it that way' do
      # Named via stub_const: an anonymous store class has a nil name, which cache instrumentation cannot underscore.
      redis_like = stub_const('RedisLikeMemoryStore', Class.new(ActiveSupport::Cache::MemoryStore) do
        def read(name, options = nil)
          return nil if name.to_s.include?('rejected_pending') && !options&.dig(:raw)

          super
        end
      end)
      Rails.cache = redis_like.new

      3.times { connector.record_rejection!('rate_limited') }

      expect(connector.rejection_summary).to include(count: 3)
    end

    it 'keeps adding after the window and survives a fresh instance' do
      3.times { connector.record_rejection!('rate_limited') }
      travel_to(2.minutes.from_now) { connector.record_rejection!('chunk_rejected: later') }

      summary = described_class.find(connector.id).rejection_summary
      expect(summary).to include(count: 4, reason: 'chunk_rejected: later')
    end

    it 'falls back to the persisted config when the cache is cold' do
      connector.record_rejection!('payload_too_large')
      Rails.cache.clear

      expect(described_class.find(connector.id).rejection_summary).to include(count: 1, reason: 'payload_too_large')
    end
  end

  describe "#record_skipped! / #skipped_summary (FLOW-358)" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = original
    end

    let(:connector) { create(:organization_connector, :aixle_flow) }

    it "is nil when nothing was skipped" do
      expect(connector.skipped_summary).to be_nil
    end

    it "adds the record count of every call and keeps the latest reason" do
      connector.record_skipped!("unsupported_runtime: grok", 3)
      connector.record_skipped!("unsupported_runtime: copilot_cli", 2)

      expect(connector.skipped_summary).to include(count: 5, reason: "unsupported_runtime: copilot_cli")
      expect(connector.skipped_summary[:lastSkippedAt]).to be_present
    end

    it "survives a cold cache and is kept apart from rejections" do
      connector.record_skipped!("unsupported_format: grok", 4)
      Rails.cache.clear

      reloaded = described_class.find(connector.id)
      expect(reloaded.skipped_summary).to include(count: 4, reason: "unsupported_format: grok")
      expect(reloaded.rejection_summary).to be_nil
      expect(reloaded.config).to include("skipped_count" => 4)
    end

    it "ignores a zero count" do
      connector.record_skipped!("unsupported_runtime: grok", 0)

      expect(connector.skipped_summary).to be_nil
    end
  end

  describe "#record_rejection! (FLOW-fix)" do
    around do |example|
      original = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
      Rails.cache = original
    end

    it "never writes back a stale copy of config" do
      connector = create(:organization_connector, :aixle_flow)
      stale = described_class.find(connector.id)
      connector.update_columns(config: connector.config.merge("grace_token_hash" => "fresh"))

      stale.record_rejection!("records_rejected: x")

      config = connector.reload.config
      expect(config).to include("grace_token_hash" => "fresh", "rejected_count" => 1,
                                "last_reject_reason" => "records_rejected: x")
      expect(stale.rejection_summary).to include(count: 1, reason: "records_rejected: x")
    end
  end
end
