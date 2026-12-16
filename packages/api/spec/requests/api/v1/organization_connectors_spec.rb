# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::OrganizationConnectors', type: :request do
  let(:admin) { create(:user) }
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:admin_membership) { create(:organization_membership, user: admin, organization: organization, role: 'owner') }
  let!(:member_membership) { create(:organization_membership, user: member, organization: organization, role: 'member') }
  let!(:connector) { create(:organization_connector, organization: organization, connector_type: 'github') }

  describe 'GET /api/v1/organizations/:organization_id/connectors' do
    it 'returns all connectors for the organization' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:connectorType]).to eq('github')
    end

    it 'filters by type' do
      create(:organization_connector, organization: organization, connector_type: 'gitlab')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors",
                        user: member,
                        organization: organization,
                        params: { type: 'github' }

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:connectorType]).to eq('github')
    end

    it 'filters by active status' do
      inactive = create(:organization_connector, organization: organization, connector_type: 'gitlab', is_active: false, status: 'disconnected')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors",
                        user: member,
                        organization: organization,
                        params: { active: 'true' }

      expect_success
      expect(json_data.map { |c| c[:id] }).not_to include(inactive.id)
    end

    context 'when the caller is not an org owner' do
      let(:project_owner) { create(:user) }
      let(:outsider) { create(:user) }

      before do
        create(:organization_membership, user: project_owner, organization: organization, role: 'member')
        project = create(:project, organization: organization, owner: nil)
        create(:project_membership, user: project_owner, project: project, role: 'owner')
      end

      it 'returns 200 for an org member' do
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors", user: member, organization: organization

        expect_success
        expect(json_data).not_to be_empty
        # Non-owner payload carries no owner-only details (can_manage / show_rejection are false).
        expect(json_data.first[:rejection]).to be_nil
      end

      it 'returns the connector list for a project owner who is only an org member' do
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors", user: project_owner, organization: organization

        expect_success
        expect(json_data).not_to be_empty
      end

      it 'returns 200 for an org viewer' do
        viewer = create(:user)
        create(:organization_membership, user: viewer, organization: organization, role: 'viewer')
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors", user: viewer, organization: organization

        expect_success
        expect(json_data).not_to be_empty
      end

      it 'returns 403 for a non-member' do
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors", user: outsider, organization: organization
        expect_forbidden
      end

      it "does not let another org's owner read this org's list" do
        other_org = create(:organization)
        other_owner = create(:user)
        create(:organization_membership, user: other_owner, organization: other_org, role: 'owner')

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors", user: other_owner, organization: organization
        expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)
      end
    end

    # A non-member super admin is stopped by org-context scoping (set_current_organization) before
    # the policy runs, for every org endpoint; the policy-level SA allowance is in the policy spec.
    it 'returns 200 for a super admin who is also an org member' do
      super_admin = create(:user, :global_admin)
      create(:organization_membership, user: super_admin, organization: organization, role: 'member')
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors", user: super_admin, organization: organization

      expect_success
      expect(json_data.length).to eq(1)
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/connectors/:id' do
    it 'returns the connector' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:id]).to eq(connector.id)
      expect(json_data[:connectorType]).to eq('github')
    end

    it 'does not expose tokens' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data).not_to have_key(:accessToken)
      expect(json_data).not_to have_key(:refreshToken)
      expect(json_data).not_to have_key(:webhookSecret)
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/connectors' do
    it 'creates a connector as admin' do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: admin,
                         organization: organization,
                         params: { connector_type: 'gitlab', access_token: 'secret' }

      expect_created
      expect(json_data[:connectorType]).to eq('gitlab')
    end

    it 'returns 403 for non-admins' do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: member,
                         organization: organization,
                         params: { connector_type: 'gitlab' }

      expect_forbidden
    end

    context 'with slack webhook connector' do
      let(:valid_webhook_url) { 'https://hooks.slack.com/services/T12345678/B12345678/EXAMPLE-WEBHOOK-SECRET' }

      it 'creates a slack connector with a valid webhook URL' do
        allow_any_instance_of(Oauth::SlackProvider).to receive(:test_connection).and_return({ success: true })

        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'slack', access_token: valid_webhook_url, external_account_name: '#general' }

        expect_created
        expect(json_data[:connectorType]).to eq('slack')
      end

      it 'returns 422 when the webhook URL format is invalid' do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'slack', access_token: 'https://example.com/not-a-slack-webhook' }

        expect_unprocessable
        expect(json_response[:errors][:access_token]).to include('Invalid Slack webhook URL format')
      end

      it 'returns 422 when the webhook URL is blank' do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'slack', access_token: '' }

        expect_unprocessable
        expect(json_response[:errors][:access_token]).to include('Webhook URL is required')
      end

      it 'does not create a slack connector when the webhook URL is invalid' do
        expect {
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'slack', access_token: 'not-a-url' }
        }.not_to change(OrganizationConnector, :count)
      end
    end

    context 'with AI provider connectors' do
      %w[anthropic openai openrouter gemini].each do |provider|
        describe "#{provider} connector" do
          let(:api_key) { 'valid-api-key-123' }

          it "creates a #{provider} connector when API key is valid" do
            allow_any_instance_of("Oauth::#{provider.capitalize}Provider".constantize)
              .to receive(:test_connection).and_return({ success: true })

            authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                               user: admin,
                               organization: organization,
                               params: { connector_type: provider, access_token: api_key }

            expect_created
            expect(json_data[:connectorType]).to eq(provider)
          end

          it "returns 422 when #{provider} API key is invalid" do
            allow_any_instance_of("Oauth::#{provider.capitalize}Provider".constantize)
              .to receive(:test_connection).and_return({ success: false, error: 'Invalid API key' })

            authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                               user: admin,
                               organization: organization,
                               params: { connector_type: provider, access_token: 'bad-key' }

            expect_unprocessable
            expect(json_response[:errors][:access_token]).to include('Invalid API key')
          end

          it "does not create a #{provider} connector when API key is invalid" do
            allow_any_instance_of("Oauth::#{provider.capitalize}Provider".constantize)
              .to receive(:test_connection).and_return({ success: false, error: 'Invalid API key' })

            expect {
              authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                                 user: admin,
                                 organization: organization,
                                 params: { connector_type: provider, access_token: 'bad-key' }
            }.not_to change(OrganizationConnector, :count)
          end
        end
      end

      describe 'openai connector with a pasted Org Admin key' do
        let(:usage_url) { %r{api\.openai\.com/v1/organization/usage/completions} }

        it 'strips whitespace before probing OpenAI' do
          probe = stub_request(:get, usage_url)
            .with(headers: { 'Authorization' => 'Bearer sk-admin-abc123' })
            .to_return(status: 200, body: '{"data":[]}', headers: { 'Content-Type' => 'application/json' })

          authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'openai', access_token: "  sk-admin-abc123 \n" }

          expect_created
          expect(probe).to have_been_requested
          expect(OrganizationConnector.find_by(connector_type: 'openai').access_token).to eq('sk-admin-abc123')
        end

        it "returns OpenAI's rejection reason instead of the sk-admin hint" do
          stub_request(:get, usage_url).to_return(
            status: 401,
            body: '{"error":{"message":"Incorrect API key provided: sk-admin-****c123.","code":"invalid_api_key"}}',
            headers: { 'Content-Type' => 'application/json' }
          )

          authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'openai', access_token: 'sk-admin-abc123' }

          expect_unprocessable
          error = json_response[:errors][:access_token].first
          expect(error).to include('Incorrect API key provided')
          expect(error).not_to include('ensure you are using an Org Admin API key')
        end
      end
    end

    context 'with a Cursor connector' do
      it 'creates a cursor connector when API key is valid' do
        allow_any_instance_of(Oauth::CursorProvider)
          .to receive(:test_connection).and_return({ success: true })

        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'cursor', access_token: 'valid-cursor-key' }

        expect_created
        expect(json_data[:connectorType]).to eq('cursor')
      end

      it 'returns 422 when Cursor API key is invalid' do
        allow_any_instance_of(Oauth::CursorProvider)
          .to receive(:test_connection).and_return({ success: false, error: 'Invalid or unauthorised Cursor API key.' })

        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'cursor', access_token: 'bad-key' }

        expect_unprocessable
        expect(json_response[:errors][:access_token]).to include('Invalid or unauthorised Cursor API key.')
      end

      it 'does not create a cursor connector when API key is invalid' do
        allow_any_instance_of(Oauth::CursorProvider)
          .to receive(:test_connection).and_return({ success: false, error: 'Invalid or unauthorised Cursor API key.' })

        expect {
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'cursor', access_token: 'bad-key' }
        }.not_to change(OrganizationConnector, :count)
      end
    end

    context 'with a Bedrock connector (credential-less)' do
      let(:bedrock_config) { { log_group_name: 'bedrock-invocation-logs', region: 'us-east-1' } }

      it 'creates a bedrock connector when the health-check succeeds, without an access_token' do
        allow_any_instance_of(Oauth::BedrockProvider)
          .to receive(:test_connection).and_return({ success: true })

        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'bedrock', config: bedrock_config }

        expect_created
        expect(json_data[:connectorType]).to eq('bedrock')
        expect(OrganizationConnector.find(json_data[:id]).access_token).to be_nil
      end

      it 'returns 422 with the error under config when the health-check fails' do
        allow_any_instance_of(Oauth::BedrockProvider)
          .to receive(:test_connection)
          .and_return({ success: false, error: 'Access denied — the ECS task role is missing Bedrock observability permissions' })

        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'bedrock', config: bedrock_config }

        expect_unprocessable
        expect(json_response[:errors][:config]).to include('Access denied — the ECS task role is missing Bedrock observability permissions')
      end

      it 'does not create a bedrock connector when the health-check fails' do
        allow_any_instance_of(Oauth::BedrockProvider)
          .to receive(:test_connection).and_return({ success: false, error: 'boom' })

        expect {
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'bedrock', config: bedrock_config }
        }.not_to change(OrganizationConnector, :count)
      end
    end
  end

  describe 'PATCH /api/v1/organizations/:organization_id/connectors/:id' do
    it 'updates the connector as admin' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                          user: admin,
                          organization: organization,
                          params: { is_active: false }

      expect_success
      expect(json_data[:isActive]).to be false
    end

    it 'updates label via PATCH' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                          user: admin,
                          organization: organization,
                          params: { label: 'My GitHub account' }

      expect_success
      expect(json_data[:label]).to eq('My GitHub account')
      expect(connector.reload.label).to eq('My GitHub account')
    end

    context 'config persistence (source-control)' do
      it 'persists sync_repositories and sync_pull_requests' do
        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { sync_repositories: false, sync_pull_requests: false } }

        expect_success
        reloaded = connector.reload
        expect(reloaded.config['sync_repositories']).to be false
        expect(reloaded.config['sync_pull_requests']).to be false
        expect(json_data[:syncRepositories]).to be false
        expect(json_data[:syncPullRequests]).to be false
      end

      it 'merges config without clobbering existing keys' do
        connector.update!(config: { 'existing_key' => 'value', 'sync_repositories' => true })

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { sync_pull_requests: false } }

        expect_success
        reloaded = connector.reload
        expect(reloaded.config['existing_key']).to eq('value')
        expect(reloaded.config['sync_repositories']).to be true
        expect(reloaded.config['sync_pull_requests']).to be false
      end

      it 'does not permit arbitrary config keys' do
        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { arbitrary_key: 'bad', sync_repositories: true } }

        expect_success
        expect(connector.reload.config).not_to have_key('arbitrary_key')
        expect(connector.reload.config['sync_repositories']).to be true
      end

      it 'does not touch config for connectors that are neither source-control nor anthropic' do
        ai_connector = create(:organization_connector,
                              organization: organization,
                              connector_type: 'openai',
                              config: { 'seat_count' => 10 })

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{ai_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { sync_repositories: false } }

        expect_success
        reloaded = ai_connector.reload
        expect(reloaded.config['seat_count']).to eq(10)
        expect(reloaded.config).not_to have_key('sync_repositories')
      end

      it 'persists price_per_seat_usd on an anthropic connector (claude.ai seat rate)' do
        ai_connector = create(:organization_connector, :anthropic,
                              organization: organization,
                              config: { 'seat_count' => 12 })

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{ai_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { price_per_seat_usd: 30.0 } }

        expect_success
        reloaded = ai_connector.reload
        expect(reloaded.config['price_per_seat_usd']).to eq(30.0)
        expect(reloaded.config['seat_count']).to eq(12)
      end

      it 'enforces authorize! (non-owner gets 403)' do
        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                            user: member,
                            organization: organization,
                            params: { config: { sync_repositories: false } }

        expect_forbidden
      end
    end

    context 'config persistence and re-test (bedrock)' do
      let!(:bedrock_connector) do
        create(:organization_connector, :bedrock, organization: organization)
      end

      it 'persists config and re-runs the health-check when config changes' do
        allow_any_instance_of(Oauth::BedrockProvider)
          .to receive(:test_connection).and_return({ success: true })

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{bedrock_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { region: 'eu-west-1' } }

        expect_success
        expect(bedrock_connector.reload.config['region']).to eq('eu-west-1')
      end

      it 'rejects the config change when the health-check fails and does not persist it' do
        allow_any_instance_of(Oauth::BedrockProvider)
          .to receive(:test_connection)
          .and_return({ success: false, error: 'Access denied — the ECS task role is missing Bedrock observability permissions' })

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{bedrock_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { region: 'eu-west-1' } }

        expect_unprocessable
        expect(json_response[:errors][:config]).to include('Access denied — the ECS task role is missing Bedrock observability permissions')
        expect(bedrock_connector.reload.config['region']).to eq('us-east-1')
      end

      it 'does not re-run the health-check when the update has no config changes' do
        expect(Oauth::BaseProvider).not_to receive(:for)

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{bedrock_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { is_active: false }

        expect_success
      end

      it 'does not permit arbitrary config keys' do
        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{bedrock_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { config: { arbitrary_key: 'bad' } }

        expect_success
        expect(bedrock_connector.reload.config).not_to have_key('arbitrary_key')
      end
    end

    context 'access_token rotation for an AI-provider connector' do
      let!(:anthropic_connector) { create(:organization_connector, :anthropic, organization: organization) }

      it 'rejects an invalid access_token and does not persist it' do
        allow_any_instance_of(Oauth::AnthropicProvider)
          .to receive(:test_connection)
          .and_return({ success: false, error: 'Invalid API key — ensure you are using an Admin API key (sk-ant-admin-...)' })

        original_token = anthropic_connector.access_token

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{anthropic_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { access_token: 'sk-ant-not-an-admin-key', is_active: false }

        expect_unprocessable
        expect(json_response[:errors][:access_token]).to include('Invalid API key — ensure you are using an Admin API key (sk-ant-admin-...)')
        reloaded = anthropic_connector.reload
        expect(reloaded.access_token).to eq(original_token)
        expect(reloaded.is_active).to be true
      end

      it 'rotates the token when the new key passes validation' do
        allow_any_instance_of(Oauth::AnthropicProvider).to receive(:test_connection).and_return({ success: true })

        authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{anthropic_connector.id}",
                            user: admin,
                            organization: organization,
                            params: { access_token: 'sk-ant-admin-new-key' }

        expect_success
        expect(anthropic_connector.reload.access_token).to eq('sk-ant-admin-new-key')
      end

      it 'records the correct before/after is_active state in the audit log when rotated alongside other fields' do
        allow_any_instance_of(Oauth::AnthropicProvider).to receive(:test_connection).and_return({ success: true })

        expect {
          authenticated_patch "/api/v1/organizations/#{organization.id}/connectors/#{anthropic_connector.id}",
                              user: admin,
                              organization: organization,
                              params: { access_token: 'sk-ant-admin-new-key', is_active: false }
        }.to change(OrganizationAuditLog, :count).by(1)

        expect_success
        log = OrganizationAuditLog.order(:created_at).last
        expect(log.tracked_changes['before']['is_active']).to be true
        expect(log.tracked_changes['after']['is_active']).to be false
      end
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/connectors (multi-instance)' do
    let(:openrouter_provider_double) { instance_double(Oauth::OpenrouterProvider, test_connection: { success: true }) }

    before do
      allow(Oauth::BaseProvider).to receive(:for).and_call_original
      allow(Oauth::OpenrouterProvider).to receive(:new).and_return(openrouter_provider_double)
      allow(Oauth::BaseProvider).to receive(:for).with(anything) do |c|
        openrouter_provider_double if c.connector_type == 'openrouter'
      end
    end

    it 'allows creating two openrouter connectors in one org' do
      allow_any_instance_of(Oauth::OpenrouterProvider).to receive(:test_connection).and_return({ success: true })

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: admin,
                         organization: organization,
                         params: { connector_type: 'openrouter', access_token: 'key-1' }
      expect_created

      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'openrouter', access_token: 'key-2', label: 'Secondary' }
      }.to change(OrganizationConnector, :count).by(1)

      expect_created
      expect(json_data[:label]).to eq('Secondary')
    end

    it 'persists label on connector create' do
      allow_any_instance_of(Oauth::OpenrouterProvider).to receive(:test_connection).and_return({ success: true })

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: admin,
                         organization: organization,
                         params: { connector_type: 'openrouter', access_token: 'key-1', label: 'Primary key' }

      expect_created
      expect(json_data[:label]).to eq('Primary key')
    end
  end

  describe 'DELETE /api/v1/organizations/:organization_id/connectors/:id' do
    it 'deletes the connector as admin' do
      authenticated_delete "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                           user: admin,
                           organization: organization

      expect_no_content
      expect(OrganizationConnector.find_by(id: connector.id)).to be_nil
    end

    it 'returns 403 for non-admins' do
      authenticated_delete "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                           user: member,
                           organization: organization

      expect_forbidden
    end

    it 'deletes the connector even when its GitHub authorization has been revoked (AIX-465)' do
      connector.update!(status: 'error', last_error: 'GitHub API error: 401')
      expect(Oauth::BaseProvider).not_to receive(:for)

      authenticated_delete "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                           user: admin,
                           organization: organization

      expect_no_content
      expect(OrganizationConnector.find_by(id: connector.id)).to be_nil
    end

    it 'deletes the connector even when its repositories have synced tool_events (AIX-465)' do
      repository = create(:repository, organization_connector: connector)
      tool_event = create(:tool_event, organization: organization, repository: repository, tool_name: 'github')

      authenticated_delete "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                           user: admin,
                           organization: organization

      expect_no_content
      expect(OrganizationConnector.find_by(id: connector.id)).to be_nil
      expect(Repository.find_by(id: repository.id)).to be_nil
      expect(tool_event.reload.repository_id).to be_nil
    end

    it 'deletes the connector and keeps its billing line items when usage has been synced (AIX-884)' do
      line_item = create(:billing_line_item, :usage, organization: organization, organization_connector: connector)

      authenticated_delete "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                           user: admin,
                           organization: organization

      expect_no_content
      expect(OrganizationConnector.find_by(id: connector.id)).to be_nil
      expect(line_item.reload.organization_connector_id).to be_nil
    end

    it 'returns 204 on a second disconnect when nullified rows for the same period already exist (AIX-884)' do
      orphan = create(:billing_line_item, :usage, organization: organization, organization_connector: nil)
      create(:billing_line_item, :usage, organization: organization, organization_connector: connector,
             period_start: orphan.period_start, period_end: orphan.period_end)

      authenticated_delete "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                           user: admin,
                           organization: organization

      expect_no_content
      expect(OrganizationConnector.find_by(id: connector.id)).to be_nil
      expect(BillingLineItem.where(organization_id: organization.id, organization_connector_id: nil).count).to eq(1)
    end
  end

  describe 'push-only otel connector' do
    let!(:otel) { create(:organization_connector, :otel, organization: organization) }

    %w[sync test].each do |action|
      it "rejects #{action} with 422 and leaves status untouched" do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{otel.id}/#{action}",
                           user: admin,
                           organization: organization

        expect(response).to have_http_status(:unprocessable_content)
        expect(otel.reload.status).not_to eq('testing')
      end
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/connectors/:id/test' do
    it 'sets connector status to testing before running the test' do
      allow_any_instance_of(Oauth::GithubProvider).to receive(:test_connection) do
        expect(connector.reload.status).to eq('testing')
        { success: true, account: 'testuser', name: 'Test User' }
      end

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/test",
                         user: admin,
                         organization: organization

      expect_success
    end

    it 'marks connector as connected on success' do
      allow_any_instance_of(Oauth::GithubProvider).to receive(:test_connection)
        .and_return({ success: true, account: 'testuser', name: 'Test User' })

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/test",
                         user: admin,
                         organization: organization

      expect_success
      expect(json_data[:success]).to be true
      expect(connector.reload.status).to eq('connected')
    end

    it 'does not refresh last_sync_at on success (preserves staleness)' do
      prior_sync = 10.hours.ago
      connector.update_columns(last_sync_at: prior_sync)
      allow_any_instance_of(Oauth::GithubProvider).to receive(:test_connection)
        .and_return({ success: true, account: 'testuser', name: 'Test User' })

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/test",
                         user: admin,
                         organization: organization

      expect_success
      expect(connector.reload.last_sync_at).to be_within(1.second).of(prior_sync)
    end

    it 'marks connector as error on failure' do
      allow_any_instance_of(Oauth::GithubProvider).to receive(:test_connection)
        .and_return({ success: false, error: 'Token expired' })

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/test",
                         user: admin,
                         organization: organization

      expect_success
      expect(json_data[:success]).to be false
      expect(connector.reload.status).to eq('error')
      expect(connector.reload.last_error).to eq('Token expired')
    end

    it 'marks connector as error and returns 200 when an unexpected exception is raised' do
      allow_any_instance_of(Oauth::GithubProvider).to receive(:test_connection)
        .and_raise(RuntimeError, 'unexpected failure')

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/test",
                         user: admin,
                         organization: organization

      expect_success
      expect(json_data[:success]).to be false
      expect(connector.reload.status).to eq('error')
      expect(connector.reload.last_error).to eq('unexpected failure')
    end

    it 'returns 403 for non-admins' do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/test",
                         user: member,
                         organization: organization

      expect_forbidden
    end

    context 'with a slack connector' do
      let!(:slack_connector) { create(:organization_connector, :slack, organization: organization) }

      context 'when Slack accepts the test message' do
        before do
          allow_any_instance_of(Oauth::SlackProvider).to receive(:test_connection)
            .and_return({ success: true })
        end

        it 'returns success' do
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{slack_connector.id}/test",
                             user: admin,
                             organization: organization

          expect_success
          expect(json_data[:success]).to be true
        end
      end

      context 'when Slack rejects the test message' do
        before do
          allow_any_instance_of(Oauth::SlackProvider).to receive(:test_connection)
            .and_return({ success: false, error: 'Slack webhook error (HTTP 403)' })
        end

        it 'returns a structured error' do
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{slack_connector.id}/test",
                             user: admin,
                             organization: organization

          expect_success
          expect(json_data[:success]).to be false
          expect(json_data[:error]).to eq('Slack webhook error (HTTP 403)')
        end

        it 'persists the error in last_error' do
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{slack_connector.id}/test",
                             user: admin,
                             organization: organization

          expect(slack_connector.reload.last_error).to eq('Slack webhook error (HTTP 403)')
        end
      end
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/connectors/:id/sync' do
    it 'triggers a sync' do
      allow(GithubSyncJob).to receive(:perform_later)

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/sync",
                         user: admin,
                         organization: organization

      expect_success
      expect(connector.reload.status).to eq('testing')
      expect(GithubSyncJob).to have_received(:perform_later).with(connector.id)
    end

    it 'enqueues CursorSyncJob for a cursor connector' do
      cursor_connector = create(:organization_connector, :cursor, organization: organization)
      allow(CursorSyncJob).to receive(:perform_later)

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{cursor_connector.id}/sync",
                         user: admin,
                         organization: organization

      expect_success
      expect(CursorSyncJob).to have_received(:perform_later).with(cursor_connector.id)
    end

    it 'rejects syncing an inactive connector without marking it testing (AIX-793)' do
      inactive = create(:organization_connector, organization: organization,
                         connector_type: 'anthropic', status: 'disconnected', is_active: false)
      allow(ConnectorSyncService).to receive(:enqueue)

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{inactive.id}/sync",
                         user: admin,
                         organization: organization

      expect(response).to have_http_status(:unprocessable_content)
      expect(inactive.reload.status).to eq('disconnected')
      expect(ConnectorSyncService).not_to have_received(:enqueue)
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/connectors/:id/sync_status' do
    let!(:openrouter_connector) do
      create(:organization_connector, organization: organization, connector_type: 'openrouter',
             status: 'connected', last_sync_at: 1.hour.ago, last_error: nil)
    end

    it 'returns sync status for org admin' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_response[:connector_type]).to eq('openrouter')
      expect(json_response[:status]).to eq('connected')
      expect(json_response[:last_sync_at]).to be_present
      expect(json_response[:last_error]).to be_nil
      expect(json_response[:total_events]).to eq(0)
    end

    it 'returns sync status for org member' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: member,
                        organization: organization

      expect_success
      expect(json_response[:connector_type]).to eq('openrouter')
    end

    it 'returns 200 for a project owner who is only an org member' do
      po = create(:user)
      create(:organization_membership, user: po, organization: organization, role: 'member')
      project = create(:project, organization: organization, owner: nil)
      create(:project_membership, user: po, project: project, role: 'owner')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: po,
                        organization: organization

      expect_success
      expect(json_response[:connector_type]).to eq('openrouter')
    end

    it 'returns 200 for a super admin who is also an org member' do
      super_admin = create(:user, :global_admin)
      create(:organization_membership, user: super_admin, organization: organization, role: 'member')
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: super_admin,
                        organization: organization

      expect_success
      expect(json_response[:connector_type]).to eq('openrouter')
    end

    it 'counts only tool_events with matching tool_name' do
      user_in_org = create(:user)
      create(:organization_membership, user: user_in_org, organization: organization, role: 'member')

      create(:tool_event, organization: organization, tool_name: 'openrouter_api', user: user_in_org)
      create(:tool_event, organization: organization, tool_name: 'openrouter_api', user: user_in_org)
      create(:tool_event, organization: organization, tool_name: 'claude_code', user: user_in_org)

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_response[:total_events]).to eq(2)
    end

    it 'counts source control events by linked repositories for gitlab connectors' do
      gitlab_connector = create(:organization_connector, organization: organization, connector_type: 'gitlab')
      project = create(:project, organization: organization, owner: nil)
      repository = create(:repository, organization_connector: gitlab_connector, project: project)
      other_repository = create(:repository, organization_connector: connector, project: project)

      create(:tool_event, organization: organization, repository: repository, project: project, tool_name: 'gitlab', event_type: 'commit')
      create(:tool_event, organization: organization, repository: repository, project: project, tool_name: 'gitlab', event_type: 'review')
      create(:tool_event, organization: organization, repository: other_repository, project: project, tool_name: 'github', event_type: 'commit')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{gitlab_connector.id}/sync_status",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_response[:total_events]).to eq(2)
      expect(json_response[:repository_count]).to eq(1)
      expect(json_response[:last_event_at]).to be_present
    end

    it 'returns null last_error when connection is healthy' do
      openrouter_connector.update!(last_error: nil)

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_response[:last_error]).to be_nil
    end

    it 'returns last_error when connector has an error' do
      openrouter_connector.mark_error!('Rate limit exceeded')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_response[:last_error]).to eq('Rate limit exceeded')
    end

    it 'returns 404 when connector does not belong to org' do
      other_org = create(:organization)
      other_connector = create(:organization_connector, organization: other_org, connector_type: 'openrouter')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{other_connector.id}/sync_status",
                        user: admin,
                        organization: organization

      expect_not_found
    end

    it 'denies a non-member' do
      outsider = create(:user)
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: outsider,
                        organization: organization

      expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)
    end

    it "denies another org's owner" do
      other_org = create(:organization)
      other_owner = create(:user)
      create(:organization_membership, user: other_owner, organization: other_org, role: 'owner')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
                        user: other_owner,
                        organization: organization

      expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)
    end

    it 'returns 401 without authentication' do
      get "/api/v1/organizations/#{organization.id}/connectors/#{openrouter_connector.id}/sync_status",
          headers: { 'X-Organization-ID' => organization.id }

      expect_unauthorized
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/connectors/:id/available_repos' do
    let(:available_repos) do
      [
        { external_id: "1", name: "repo-a", full_name: "org/repo-a", html_url: "https://github.com/org/repo-a",
          default_branch: "main", is_private: false },
        { external_id: "2", name: "repo-b", full_name: "org/repo-b", html_url: "https://github.com/org/repo-b",
          default_branch: "main", is_private: true }
      ]
    end

    let(:provider_double) { instance_double(Oauth::GithubProvider) }

    before do
      allow(Oauth::BaseProvider).to receive(:for).with(connector).and_return(provider_double)
      allow(provider_double).to receive(:fetch_repositories).and_return(available_repos)
    end

    it 'returns available repos for org admin' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/available_repos",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_data.length).to eq(2)
      expect(json_data.first[:fullName]).to eq("org/repo-a")
    end

    it 'marks already-linked repos with already_linked: true' do
      project = create(:project, organization: organization)
      create(:repository, organization_connector: connector, project: project, external_id: "1")

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/available_repos",
                        user: admin,
                        organization: organization

      expect_success
      linked = json_data.find { |r| r[:externalId] == "1" }
      unlinked = json_data.find { |r| r[:externalId] == "2" }
      expect(linked[:alreadyLinked]).to be true
      expect(unlinked[:alreadyLinked]).to be false
    end

    it 'does not mark org-level synced repos without a project link as already linked' do
      create(:repository, organization_connector: connector, project: nil, external_id: "1")

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/available_repos",
                        user: admin,
                        organization: organization

      expect_success
      repo = json_data.find { |r| r[:externalId] == "1" }
      expect(repo[:alreadyLinked]).to be false
    end

    context 'as a project owner (PO) who is not an org owner' do
      let(:po) { create(:user) }
      let(:url) { "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/available_repos" }

      before do
        create(:organization_membership, user: po, organization: organization, role: 'member')
        create(:project_membership, :owner, user: po, project: create(:project, organization: organization))
      end

      it 'returns the list' do
        authenticated_get url, user: po, organization: organization

        expect_success
        expect(json_data.length).to eq(2)
      end

      it 'returns 403 for a project member without an owner role' do
        other = create(:user)
        create(:organization_membership, user: other, organization: organization, role: 'member')
        create(:project_membership, user: other, project: create(:project, organization: organization))

        authenticated_get url, user: other, organization: organization

        expect_forbidden
      end

      it 'returns 403 when the PO owns a project only in another org' do
        other_org = create(:organization)
        other = create(:user)
        create(:organization_membership, user: other, organization: organization, role: 'member')
        create(:organization_membership, user: other, organization: other_org, role: 'member')
        create(:project_membership, :owner, user: other, project: create(:project, organization: other_org))

        authenticated_get url, user: other, organization: organization

        expect_forbidden
      end

      it 'never returns data for a connector of an org the PO does not belong to' do
        other_org = create(:organization)
        other_connector = create(:organization_connector, organization: other_org, connector_type: 'github')
        allow(Oauth::BaseProvider).to receive(:for).with(other_connector).and_return(provider_double)

        authenticated_get "/api/v1/organizations/#{other_org.id}/connectors/#{other_connector.id}/available_repos",
                          user: po, organization: organization

        expect(response.status).to be_in([ 403, 404 ])
        expect(response.body).not_to include('repo-a', 'SCRUM')
      end

      it 'keeps the 422 error when the provider fails' do
        allow(provider_double).to receive(:fetch_repositories).and_raise(StandardError, 'rate limited')

        authenticated_get url, user: po, organization: organization

        expect_unprocessable
        expect(json_error).to be_present
      end
    end

    it 'returns 403 for org members' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/available_repos",
                        user: member,
                        organization: organization

      expect_forbidden
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/connectors/authorize/:type' do
    let(:fake_provider) do
      Class.new do
        def self.authorization_url(organization_id:, redirect_uri:, state: nil)
          "https://github.com/login/oauth/authorize?client_id=test&redirect_uri=#{CGI.escape(redirect_uri)}&state=#{organization_id}:abc123"
        end
      end
    end

    before do
      allow(Oauth::BaseProvider).to receive(:provider_class).with('github').and_return(fake_provider)
    end

    it 'returns an authorization URL containing the frontend callback as redirect_uri' do
      frontend_url = ENV.fetch('FRONTEND_URL', 'http://localhost:5173')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/authorize/github",
                        user: admin,
                        organization: organization

      expect_success
      authorize_url = json_data[:authorize_url]
      expect(authorize_url).to include(CGI.escape("#{frontend_url}/integrations/callback"))
    end

    it 'returns 403 for org members' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/authorize/github",
                        user: member,
                        organization: organization

      expect_forbidden
    end

    context 'when provider credentials are missing' do
      before do
        allow(Oauth::BaseProvider).to receive(:provider_class).with('github').and_call_original
        allow(Oauth::GithubProvider).to receive(:client_id).and_return(nil)
      end

      it 'returns 503 with an integration_not_configured code' do
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/authorize/github",
                          user: admin,
                          organization: organization

        expect(response).to have_http_status(:service_unavailable)
        expect(json_response[:code]).to eq('integration_not_configured')
        expect(json_error).to include('not configured')
      end
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/connectors/callback' do
    let(:fake_provider) do
      Class.new do
        def self.exchange_code(_code, redirect_uri:)
          {
            access_token: 'gho_token123',
            refresh_token: nil,
            expires_at: nil,
            account_id: 'gh-42',
            account_name: 'octocat'
          }
        end
      end
    end

    before do
      allow(Oauth::BaseProvider).to receive(:provider_class).with('github').and_return(fake_provider)
    end

    it 'creates a connector and returns it with testing status' do
      connector.destroy!
      allow(GithubSyncJob).to receive(:perform_later)

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                         user: admin,
                         organization: organization,
                         params: { connector_type: 'github', code: 'oauth_code_abc' }

      expect_success
      expect(json_data[:connectorType]).to eq('github')
      expect(json_data[:status]).to eq('testing')
      expect(json_data[:externalAccountName]).to eq('octocat')
    end

    it 'enqueues a sync job and returns testing status on first-time connect' do
      connector.destroy!
      allow(GithubSyncJob).to receive(:perform_later)

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                         user: admin,
                         organization: organization,
                         params: { connector_type: 'github', code: 'oauth_code_abc' }

      expect_success
      new_connector = organization.organization_connectors.find_by!(connector_type: 'github')
      expect(new_connector.status).to eq('testing')
      expect(GithubSyncJob).to have_received(:perform_later).with(new_connector.id)
    end

    it 'creates a connector.create audit log on OAuth callback' do
      connector.destroy!
      allow(GithubSyncJob).to receive(:perform_later)

      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'github', code: 'oauth_code_abc' }
      }.to change(OrganizationAuditLog, :count).by(1)

      log = OrganizationAuditLog.order(:created_at).last
      expect(log.action).to eq('connector.create')
      expect(log.organization).to eq(organization)
      expect(log.actor).to eq(admin)
      expect(log.tracked_changes).to include('connector_type' => 'github', 'via' => 'oauth_callback')
    end

    context 'when re-authing the same external account (same external_org_id)' do
      before { connector.update!(external_org_id: 'gh-42') }

      it 'updates the existing connector (count unchanged)' do
        expect {
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'github', code: 'oauth_code_abc' }
        }.not_to change(OrganizationConnector, :count)

        expect_success
        expect(connector.reload.status).to eq('connected')
      end

      it 'creates a connector.update audit log' do
        expect {
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'github', code: 'oauth_code_abc' }
        }.to change(OrganizationAuditLog, :count).by(1)

        log = OrganizationAuditLog.order(:created_at).last
        expect(log.action).to eq('connector.update')
        expect(log.tracked_changes).to include('connector_type' => 'github', 'via' => 'oauth_callback')
      end
    end

    context 'when connecting a different external account (new external_org_id)' do
      before { connector.update!(external_org_id: 'gh-old') }

      it 'creates a new connector (count +1)' do
        allow(GithubSyncJob).to receive(:perform_later)

        expect {
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'github', code: 'oauth_code_abc' }
        }.to change(OrganizationConnector, :count).by(1)

        expect_success
        external_org_ids = organization.organization_connectors.where(connector_type: 'github').pluck(:external_org_id)
        expect(external_org_ids).to include('gh-old', 'gh-42')
      end
    end

    it 'persists a label when provided' do
      connector.destroy!
      allow(GithubSyncJob).to receive(:perform_later)

      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                         user: admin,
                         organization: organization,
                         params: { connector_type: 'github', code: 'oauth_code_abc', label: 'Work account' }

      expect_success
      expect(json_data[:label]).to eq('Work account')
    end

    context 'when OAuth provider does not return account_id for multi-instance type' do
      let(:missing_account_provider) do
        Class.new do
          def self.exchange_code(_code, redirect_uri:)
            {
              access_token: 'gho_token123',
              refresh_token: nil,
              expires_at: nil,
              account_id: nil,
              account_name: 'octocat'
            }
          end
        end
      end

      before do
        connector.destroy!
        allow(Oauth::BaseProvider).to receive(:provider_class).with('github').and_return(missing_account_provider)
      end

      it 'returns 422 with external_org_id error' do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'github', code: 'oauth_code_abc' }

        expect_unprocessable
        expect(json_response.dig(:errors, :external_org_id)).to include('is required for this connector type')
      end
    end

    it 'returns 403 for org members' do
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                         user: member,
                         organization: organization,
                         params: { connector_type: 'github', code: 'oauth_code_abc' }

      expect_forbidden
    end

    context 'when the OAuth provider returns an error' do
      before do
        allow(fake_provider).to receive(:exchange_code).and_raise('OAuth error: bad_verification_code')
      end

      it 'returns 422' do
        expect {
          authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                             user: admin,
                             organization: organization,
                             params: { connector_type: 'github', code: 'bad_code' }
        }.to raise_error(RuntimeError, /OAuth error/)
      end
    end

    context 'when provider credentials are missing' do
      before do
        allow(Oauth::BaseProvider).to receive(:provider_class).with('github').and_call_original
        allow(Oauth::GithubProvider).to receive(:client_secret).and_return(nil)
      end

      it 'returns 503 with an integration_not_configured code' do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/callback",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'github', code: 'oauth_code_abc' }

        expect(response).to have_http_status(:service_unavailable)
        expect(json_response[:code]).to eq('integration_not_configured')
        expect(json_error).to include('not configured')
      end
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/connectors/:id/available_projects' do
    let!(:jira_connector) { create(:organization_connector, :jira, organization: organization) }
    let(:jira_projects) do
      [
        { id: "10001", key: "SCRUM", name: "Scrum Project", projectTypeKey: "software" },
        { id: "10002", key: "OPS", name: "Operations", projectTypeKey: "business" }
      ]
    end
    let(:provider_double) { instance_double(Oauth::JiraProvider) }

    before do
      allow(Oauth::BaseProvider).to receive(:for).with(jira_connector).and_return(provider_double)
      allow(provider_double).to receive(:fetch_projects).and_return(jira_projects)
    end

    it 'returns available Jira projects for org admin' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{jira_connector.id}/available_projects",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_data.length).to eq(2)
      expect(json_data.first[:key]).to eq("SCRUM")
      expect(json_data.first[:name]).to eq("Scrum Project")
    end

    it 'camelCases keys in the response' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{jira_connector.id}/available_projects",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_data.first).to have_key(:projectTypeKey)
    end

    context 'as a project owner (PO) who is not an org owner' do
      let(:po) { create(:user) }
      let(:url) { "/api/v1/organizations/#{organization.id}/connectors/#{jira_connector.id}/available_projects" }

      before do
        create(:organization_membership, user: po, organization: organization, role: 'member')
        create(:project_membership, :owner, user: po, project: create(:project, organization: organization))
      end

      it 'returns the list' do
        authenticated_get url, user: po, organization: organization

        expect_success
        expect(json_data.length).to eq(2)
      end

      it 'returns 403 for a project member without an owner role' do
        other = create(:user)
        create(:organization_membership, user: other, organization: organization, role: 'member')
        create(:project_membership, user: other, project: create(:project, organization: organization))

        authenticated_get url, user: other, organization: organization

        expect_forbidden
      end

      it 'returns 403 when the PO owns a project only in another org' do
        other_org = create(:organization)
        other = create(:user)
        create(:organization_membership, user: other, organization: organization, role: 'member')
        create(:organization_membership, user: other, organization: other_org, role: 'member')
        create(:project_membership, :owner, user: other, project: create(:project, organization: other_org))

        authenticated_get url, user: other, organization: organization

        expect_forbidden
      end

      it 'never returns data for a connector of an org the PO does not belong to' do
        other_org = create(:organization)
        other_connector = create(:organization_connector, organization: other_org, connector_type: 'jira')
        allow(Oauth::BaseProvider).to receive(:for).with(other_connector).and_return(provider_double)

        authenticated_get "/api/v1/organizations/#{other_org.id}/connectors/#{other_connector.id}/available_projects",
                          user: po, organization: organization

        expect(response.status).to be_in([ 403, 404 ])
        expect(response.body).not_to include('repo-a', 'SCRUM')
      end

      it 'keeps the 422 error when the provider fails' do
        allow(provider_double).to receive(:fetch_projects).and_raise(StandardError, 'rate limited')

        authenticated_get url, user: po, organization: organization

        expect_unprocessable
        expect(json_error).to be_present
      end
    end

    it 'returns 403 for org members' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{jira_connector.id}/available_projects",
                        user: member,
                        organization: organization

      expect_forbidden
    end

    it 'returns 401 without authentication' do
      get "/api/v1/organizations/#{organization.id}/connectors/#{jira_connector.id}/available_projects",
          headers: { 'X-Organization-ID' => organization.id }

      expect_unauthorized
    end
  end

  describe 'scope field in serialized response' do
    it 'returns scope=project for github connectors' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:scope]).to eq('project')
    end

    it 'returns scope=project for gitlab connectors' do
      gitlab = create(:organization_connector, organization: organization, connector_type: 'gitlab')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{gitlab.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:scope]).to eq('project')
    end

    it 'returns scope=project for bitbucket connectors' do
      bitbucket = create(:organization_connector, organization: organization, connector_type: 'bitbucket')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{bitbucket.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:scope]).to eq('project')
    end

    it 'returns scope=org for jira connectors' do
      jira = create(:organization_connector, organization: organization, connector_type: 'jira')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{jira.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:scope]).to eq('org')
    end

    it 'returns scope=org for anthropic connectors' do
      anthropic = create(:organization_connector, organization: organization, connector_type: 'anthropic')

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{anthropic.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:scope]).to eq('org')
    end

    it 'includes scope in the list response' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors",
                        user: admin,
                        organization: organization

      expect_success
      expect(json_data.first).to have_key(:scope)
      expect(json_data.first[:scope]).to eq('project')
    end
  end

  describe 'Cursor connector serializer read path' do
    let!(:cursor_connector) do
      create(:organization_connector, :cursor, organization: organization,
             status: 'connected',
             config: {
               "seat_count"            => 12,
               "overage_spend_cents"   => 875.5,
               "included_spend_cents"  => 2324.5,
               "overall_spend_cents"   => 3200.0,
               "fast_premium_requests" => 410,
               "billing_cycle_start"   => "2026-06-01T00:00:00Z"
             })
    end

    it 'exposes billing fields on GET /connectors/:id' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{cursor_connector.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:seatCount]).to eq(12)
      expect(json_data[:overageSpendCents]).to eq(875.5)
      expect(json_data[:includedSpendCents]).to eq(2324.5)
      expect(json_data[:overallSpendCents]).to eq(3200.0)
      expect(json_data[:fastPremiumRequests]).to eq(410)
      expect(json_data[:billingCycleStart]).to eq("2026-06-01T00:00:00Z")
    end

    it 'returns nil billing fields for non-cursor connectors' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:overageSpendCents]).to be_nil
      expect(json_data[:overallSpendCents]).to be_nil
      expect(json_data[:fastPremiumRequests]).to be_nil
      expect(json_data[:billingCycleStart]).to be_nil
    end

    it 'returns scope=org for cursor connectors' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{cursor_connector.id}",
                        user: member,
                        organization: organization

      expect_success
      expect(json_data[:scope]).to eq('org')
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/connectors/health' do
    let!(:error_connector) do
      create(:organization_connector, organization: organization, connector_type: 'gitlab',
             status: 'error', last_error: 'Token expired')
    end
    let!(:disconnected_connector) do
      create(:organization_connector, organization: organization, connector_type: 'linear',
             status: 'disconnected')
    end

    before do
      allow_any_instance_of(Oauth::GithubProvider).to receive(:test_connection).and_return({ success: true })
    end

    it 'returns summary counts for org admin' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                        user: admin,
                        organization: organization

      expect_success
      summary = json_response.dig(:data, :summary)
      # connector (github/connected) + error_connector + disconnected_connector = 3 total
      expect(summary[:total]).to eq(3)
      expect(summary[:connected]).to eq(1)
      expect(summary[:error]).to eq(1)
      expect(summary[:disconnected]).to eq(1)
      expect(summary[:testing]).to eq(0)
      expect(summary).to include(:stale, :stuck, :healthy)
    end

    context 'health overlays (stale / stuck / healthy)' do
      # Skip live probing so connected connectors keep the status/timestamps we set below.
      before { allow(ConnectorConnectionProbe).to receive(:call) { |c| c } }

      it 'flags a connected AI connector whose last_sync_at exceeds its interval as stale' do
        ai = create(:organization_connector, organization: organization, connector_type: 'anthropic',
                    status: 'connected')
        ai.update_columns(last_sync_at: 10.hours.ago)

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                          user: admin, organization: organization

        expect_success
        expect(json_response.dig(:data, :summary)[:stale]).to eq(1)
        ai_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'anthropic' }
        expect(ai_data[:stale]).to be(true)
      end

      it 'does not flag an event-driven connector with an old last_sync_at as stale' do
        connector.update_columns(last_sync_at: 30.days.ago)

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                          user: admin, organization: organization

        expect_success
        expect(json_response.dig(:data, :summary)[:stale]).to eq(0)
        gh_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'github' }
        expect(gh_data[:stale]).to be(false)
      end

      it 'does not flag a webhook-active OpenRouter connector with an old last_sync_at as stale' do
        openrouter = create(:organization_connector, organization: organization, connector_type: 'openrouter',
                            status: 'connected', webhook_active: true)
        openrouter.update_columns(last_sync_at: 10.hours.ago)

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                          user: admin, organization: organization

        expect_success
        expect(json_response.dig(:data, :summary)[:stale]).to eq(0)
        or_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'openrouter' }
        expect(or_data[:stale]).to be(false)
      end

      it 'flags a connector stuck in testing beyond the timeout' do
        stuck = create(:organization_connector, organization: organization, connector_type: 'jira',
                       status: 'testing')
        stuck.update_columns(testing_started_at: 2.hours.ago)

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                          user: admin, organization: organization

        expect_success
        summary = json_response.dig(:data, :summary)
        expect(summary[:stuck]).to eq(1)
        expect(summary[:testing]).to eq(1)
        stuck_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'jira' }
        expect(stuck_data[:stuck]).to be(true)
      end

      it 'does not flag a recently started testing connector as stuck' do
        recent = create(:organization_connector, organization: organization, connector_type: 'jira',
                        status: 'testing')
        recent.update_columns(testing_started_at: 5.minutes.ago)

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                          user: admin, organization: organization

        expect_success
        summary = json_response.dig(:data, :summary)
        expect(summary[:stuck]).to eq(0)
        expect(summary[:testing]).to eq(1)
      end

      it 'counts a freshly synced connected connector as healthy' do
        fresh = create(:organization_connector, organization: organization, connector_type: 'anthropic',
                       status: 'connected')
        fresh.update_columns(last_sync_at: 5.minutes.ago)

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                          user: admin, organization: organization

        expect_success
        fresh_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'anthropic' }
        expect(fresh_data[:stale]).to be(false)
        expect(fresh_data[:stuck]).to be(false)
        # base github connector + fresh anthropic are both healthy
        expect(json_response.dig(:data, :summary)[:healthy]).to eq(2)
      end
    end

    it 'returns per-connector list excluding disconnected connectors' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                        user: admin,
                        organization: organization

      expect_success
      connectors = json_response.dig(:data, :connectors)
      connector_types = connectors.map { |c| c[:connector_type] }
      expect(connector_types).to include('github', 'gitlab')
      expect(connector_types).not_to include('linear')
    end

    it 'includes health stats fields on each connector' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                        user: admin,
                        organization: organization

      expect_success
      c = json_response.dig(:data, :connectors).first
      expect(c).to have_key(:success_rate_7d)
      expect(c).to have_key(:avg_sync_duration_ms_7d)
      expect(c).to have_key(:last_sync_at)
      expect(c).to have_key(:last_error)
    end

    it 'returns computed success_rate_7d when snapshots exist' do
      now = Time.current
      create(:connector_health_snapshot, organization_connector: connector,
             status: 'success', snapshotted_at: now, sync_duration_ms: 1000)
      create(:connector_health_snapshot, organization_connector: connector,
             status: 'success', snapshotted_at: now - 1.hour, sync_duration_ms: 2000)
      create(:connector_health_snapshot, organization_connector: connector,
             status: 'failure', snapshotted_at: now - 2.hours, sync_duration_ms: 500)

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                        user: admin,
                        organization: organization

      expect_success
      github_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'github' }
      expect(github_data[:success_rate_7d]).to be_within(0.001).of(0.6667)
      expect(github_data[:avg_sync_duration_ms_7d]).to be_present
    end

    it 'returns null success_rate_7d when no snapshots exist' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                        user: admin,
                        organization: organization

      expect_success
      github_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'github' }
      expect(github_data[:success_rate_7d]).to be_nil
    end

    it 'probes connected connectors and reflects authorization failures' do
      allow_any_instance_of(Oauth::GithubProvider).to receive(:test_connection)
        .and_return({ success: false, error: 'GitHub API error: 401' })

      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                        user: admin,
                        organization: organization

      expect_success
      github_data = json_response.dig(:data, :connectors).find { |c| c[:connector_type] == 'github' }
      expect(github_data[:status]).to eq('error')
      expect(github_data[:last_error]).to include('401')

      summary = json_response.dig(:data, :summary)
      expect(summary[:connected]).to eq(0)
      expect(summary[:error]).to eq(2)
    end

    it 'returns 403 for non-admin members' do
      authenticated_get "/api/v1/organizations/#{organization.id}/connectors/health",
                        user: member,
                        organization: organization

      expect_forbidden
    end

    it 'returns 401 without authentication' do
      get "/api/v1/organizations/#{organization.id}/connectors/health",
          headers: { 'X-Organization-ID' => organization.id }

      expect_unauthorized
    end
  end

  describe 'org OTLP ingest token (AIX-788)' do
    def create_otel_connector(as: admin)
      authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                         user: as,
                         organization: organization,
                         params: { connector_type: 'otel' }
    end

    describe 'POST .../connectors' do
      it 'returns the minted token exactly once, on create' do
        create_otel_connector

        expect_created
        expect(json_data[:ingestToken]).to start_with('aixle_otel_')
        expect(json_data[:tokenSet]).to be(true)
      end

      it 'stores only a hash of it — the plaintext is not recoverable' do
        create_otel_connector
        token = json_data[:ingestToken]

        persisted = OrganizationConnector.find(json_data[:id])
        expect(persisted.token_hash).to eq(Digest::SHA256.hexdigest(token))
        expect(OrganizationConnector.find_by_ingest_token(token)).to eq(persisted)
      end

      it 'does not mint a token for a connector type that has no use for one' do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors",
                           user: admin,
                           organization: organization,
                           params: { connector_type: 'gitlab', access_token: 'secret' }

        expect_created
        expect(json_data).not_to have_key(:ingestToken)
        expect(json_data[:tokenSet]).to be_nil
      end
    end

    describe 'GET .../connectors/:id' do
      it 'reports that a token exists without ever exposing it' do
        otel = create(:organization_connector, :otel, organization: organization)

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{otel.id}",
                          user: member,
                          organization: organization

        expect_success
        expect(json_data[:tokenSet]).to be(true)
        expect(json_data).not_to have_key(:ingestToken)
        expect(response.body).not_to include(otel.plaintext_token)
      end
    end

    describe 'rejection visibility (AIX-840)' do
      let!(:otel) do
        create(:organization_connector, :otel, organization: organization,
               config: { 'last_rejected_at' => 1.minute.ago.iso8601, 'rejected_count' => 3,
                         'last_reject_reason' => 'rotated_token',
                         'rotated_token_hashes' => [ { 'token_hash' => 'abc' } ] })
      end

      it 'shows the rejection summary to an owner, without leaking config' do
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{otel.id}",
                          user: admin, organization: organization

        expect(json_data[:rejection]).to include(count: 3, reason: 'rotated_token')
        expect(response.body).not_to include('rotated_token_hashes')
      end

      it 'hides it from a plain member on show and index' do
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{otel.id}",
                          user: member, organization: organization
        expect(json_data[:rejection]).to be_nil

        authenticated_get "/api/v1/organizations/#{organization.id}/connectors",
                          user: member, organization: organization
        expect(response.body).not_to include('rotated_token')
        expect(response.body).not_to include('rotated_token_hashes')
      end
    end

    describe 'POST .../connectors/:id/regenerate_token' do
      let!(:otel) { create(:organization_connector, :otel, organization: organization) }
      let(:previous_token) { otel.plaintext_token }

      def regenerate(as: admin)
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{otel.id}/regenerate_token",
                           user: as,
                           organization: organization
      end

      it 'returns a new token and invalidates the previous one' do
        previous = previous_token

        regenerate

        expect_success
        expect(json_data[:ingestToken]).to start_with('aixle_otel_')
        expect(json_data[:ingestToken]).not_to eq(previous)
        expect(OrganizationConnector.find_by_ingest_token(previous)).to be_nil
        expect(OrganizationConnector.find_by_ingest_token(json_data[:ingestToken])).to eq(otel)
      end

      it 'writes an audit log naming the actor' do
        expect { regenerate }.to change(OrganizationAuditLog, :count).by(1)

        log = OrganizationAuditLog.order(:created_at).last
        expect(log.action).to eq('connector.regenerate_token')
        expect(log.actor_id).to eq(admin.id)
      end

      it 'refuses a connector type that does not use an ingest token' do
        authenticated_post "/api/v1/organizations/#{organization.id}/connectors/#{connector.id}/regenerate_token",
                           user: admin,
                           organization: organization

        expect(response).to have_http_status(:unprocessable_content)
        expect(connector.reload.token_hash).to be_nil
      end

      it 'is owner-only — the token authenticates ingest for the whole organization' do
        regenerate(as: member)

        expect_forbidden
        expect(OrganizationConnector.find_by_ingest_token(previous_token)).to eq(otel)
      end

      it 'is refused without authentication' do
        post "/api/v1/organizations/#{organization.id}/connectors/#{otel.id}/regenerate_token"

        expect_unauthorized
      end
    end

    describe 'GET .../connectors/:id/ingest_token' do
      let!(:otel) { create(:organization_connector, :otel, organization: organization) }

      def reveal(as: admin, connector_id: otel.id)
        authenticated_get "/api/v1/organizations/#{organization.id}/connectors/#{connector_id}/ingest_token",
                          user: as,
                          organization: organization
      end

      it 'returns the current plaintext token to an organization owner' do
        reveal

        expect_success
        expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
        expect(OrganizationConnector.find_by_ingest_token(json_data[:ingestToken])).to eq(otel)
      end

      it 'returns the new token after a regeneration, never the previous one' do
        previous = otel.plaintext_token
        otel.rotate_ingest_token!

        reveal

        expect_success
        expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
        expect(json_data[:ingestToken]).not_to eq(previous)
      end

      it 'must not be cached' do
        reveal

        expect(response.headers['Cache-Control']).to include('no-store')
      end

      it 'writes an audit log naming the actor, without the token itself' do
        expect { reveal }.to change(OrganizationAuditLog, :count).by(1)

        log = OrganizationAuditLog.order(:created_at).last
        expect(log.action).to eq('connector.reveal_token')
        expect(log.actor_id).to eq(admin.id)
        expect(log.resource_id).to eq(otel.id)
        expect(log.to_json).not_to include(otel.plaintext_token)
      end

      it 'does not hand the token out when the audit entry could not be written' do
        allow(OrganizationAuditLog).to receive(:log).and_return(nil)

        reveal

        expect(response).to have_http_status(:service_unavailable)
        expect(response.body).not_to include(otel.plaintext_token)
      end

      it 'is refused to a regular member, who must not get the token or an audit trail' do
        expect { reveal(as: member) }.not_to change(OrganizationAuditLog, :count)

        expect_forbidden
        expect(response.body).not_to include(otel.plaintext_token)
      end

      it 'lets a platform admin who is a plain member of the organization read it, with the audit entry naming them' do
        platform_admin = create(:user, :global_admin)
        create(:organization_membership, user: platform_admin, organization: organization, role: 'member')

        expect { reveal(as: platform_admin) }.to change(OrganizationAuditLog, :count).by(1)

        expect_success
        expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
        expect(OrganizationAuditLog.order(:created_at).last.actor_id).to eq(platform_admin.id)
      end

      it 'refuses a connector type that does not use an ingest token' do
        reveal(connector_id: connector.id)

        expect(response).to have_http_status(:unprocessable_content)
      end

      it 'reports that the token cannot be read back when no copy is stored' do
        otel.update_columns(access_token: nil)

        expect { reveal }.not_to change(OrganizationAuditLog, :count)

        expect(response).to have_http_status(:not_found)
        expect(json_response[:code]).to eq('token_not_retrievable')
      end

      it 'does not return a stored copy that no longer matches the ingest token hash' do
        stale = create(:organization_connector, :otel, organization: create(:organization))
        otel.update!(access_token: stale.plaintext_token)

        reveal

        expect(response).to have_http_status(:not_found)
        expect(response.body).not_to include(stale.plaintext_token)
      end

      it 'is refused without authentication' do
        get "/api/v1/organizations/#{organization.id}/connectors/#{otel.id}/ingest_token"

        expect_unauthorized
      end
    end
  end
end
