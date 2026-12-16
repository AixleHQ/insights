# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::ProjectConnectors', type: :request do
  let(:org_admin) { create(:user) }
  let(:project_member) { create(:user) }
  let(:non_member) { create(:user) }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }
  let!(:connector) { create(:project_connector, project: project, connector_type: 'anthropic') }

  before do
    create(:organization_membership, user: org_admin, organization: organization, role: 'owner')
    create(:organization_membership, user: project_member, organization: organization, role: 'member')
    create(:project_membership, user: org_admin, project: project, role: "owner")
    create(:project_membership, user: project_member, project: project, role: 'member')
  end

  describe 'GET /api/v1/projects/:project_id/connectors' do
    it 'returns all connectors for the project for an org admin' do
      authenticated_get "/api/v1/projects/#{project.id}/connectors",
                        user: org_admin,
                        organization: organization

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:connectorType]).to eq('anthropic')
    end

    it 'returns connectors for a project member' do
      authenticated_get "/api/v1/projects/#{project.id}/connectors",
                        user: project_member,
                        organization: organization

      expect_success
      expect(json_data.length).to eq(1)
    end

    it 'returns 404 for non-members (project not visible via authorized_scope)' do
      authenticated_get "/api/v1/projects/#{project.id}/connectors",
                        user: non_member

      expect_not_found
    end

    it 'filters by type' do
      create(:project_connector, project: project, connector_type: 'openai')

      authenticated_get "/api/v1/projects/#{project.id}/connectors",
                        user: org_admin,
                        organization: organization,
                        params: { type: 'anthropic' }

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:connectorType]).to eq('anthropic')
    end

    it 'filters by active status' do
      inactive = create(:project_connector, :inactive, project: project, connector_type: 'openai')

      authenticated_get "/api/v1/projects/#{project.id}/connectors",
                        user: org_admin,
                        organization: organization,
                        params: { active: 'true' }

      expect_success
      expect(json_data.map { |c| c[:id] }).not_to include(inactive.id)
    end

    it 'does not expose stale lastError when status is connected' do
      connector.update_columns(status: 'connected', is_active: true, last_error: 'stale from prior failure')

      authenticated_get "/api/v1/projects/#{project.id}/connectors",
                        user: org_admin,
                        organization: organization

      expect_success
      row = json_data.find { |c| c[:id] == connector.id }
      expect(row[:status]).to eq('connected')
      expect(row[:lastError]).to be_nil
    end
  end

  describe 'GET /api/v1/projects/:project_id/connectors/:id' do
    it 'returns the connector' do
      authenticated_get "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                        user: project_member,
                        organization: organization

      expect_success
      expect(json_data[:id]).to eq(connector.id)
      expect(json_data[:connectorType]).to eq('anthropic')
    end

    it 'does not expose tokens' do
      authenticated_get "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                        user: project_member,
                        organization: organization

      expect_success
      expect(json_data).not_to have_key(:accessToken)
      expect(json_data).not_to have_key(:refreshToken)
    end

    it 'returns 404 for non-members (project not visible via authorized_scope)' do
      authenticated_get "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                        user: non_member

      expect_not_found
    end
  end

  describe 'POST /api/v1/projects/:project_id/connectors' do
    # Use a fresh project with no existing connectors to avoid uniqueness conflicts
    let(:fresh_project) { create(:project, organization: organization) }
    before do
      create(:project_membership, user: org_admin, project: fresh_project, role: "owner")
      allow(AiUsageSyncJob).to receive(:perform_async)
    end

    context 'with Slack connector' do
      let(:valid_webhook_url) { 'https://hooks.slack.com/services/T00000000/B00000000/EXAMPLE-WEBHOOK-SECRET' }

      it 'creates a slack connector when webhook URL is valid' do
        allow_any_instance_of(Oauth::SlackProvider)
          .to receive(:test_connection).and_return({ success: true })

        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'slack', access_token: valid_webhook_url,
                                     external_org_name: '#general' }

        expect_created
        expect(json_data[:connectorType]).to eq('slack')
        expect(json_data[:isActive]).to be true
        expect(json_data[:externalAccountName]).to eq('#general')
      end

      it 'returns 422 when webhook URL format is invalid' do
        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'slack', access_token: 'not-a-valid-url' }

        expect_unprocessable
        expect(json_response[:errors][:access_token]).to include('Invalid Slack webhook URL format')
      end

      it 'does not keep a slack connector row when URL is invalid' do
        expect {
          authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                             user: org_admin,
                             organization: organization,
                             params: { connector_type: 'slack', access_token: 'bad-url' }
        }.not_to change(ProjectConnector, :count)

        expect_unprocessable
        expect(ProjectConnector.find_by(project_id: fresh_project.id, connector_type: 'slack')).to be_nil
      end

      it 'stores the channel name in external_org_name' do
        allow_any_instance_of(Oauth::SlackProvider)
          .to receive(:test_connection).and_return({ success: true })

        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'slack', access_token: valid_webhook_url,
                                     external_org_name: '#alerts' }

        saved = ProjectConnector.find_by!(project_id: fresh_project.id, connector_type: 'slack')
        expect(saved.external_org_name).to eq('#alerts')
      end
    end

    context 'with AI provider connectors' do
      %w[anthropic openai openrouter gemini].each do |provider|
        describe "#{provider} connector" do
          let(:api_key) { 'valid-api-key-123' }
          let(:provider_class) { "Oauth::#{provider.capitalize}Provider".constantize }

          it "creates a #{provider} connector with is_active: true when API key is valid" do
            allow_any_instance_of(provider_class)
              .to receive(:test_connection).and_return({ success: true })

            authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                               user: org_admin,
                               organization: organization,
                               params: { connector_type: provider, access_token: api_key }

            expect_created
            expect(json_data[:connectorType]).to eq(provider)
            expect(json_data[:isActive]).to be true
          end

          # A blank last_sync_at makes the first run use the provider's full initial window
          # instead of the 7-day recurring one (AIX-885).
          it "starts a full usage backfill for the new #{provider} connector" do
            allow_any_instance_of(provider_class)
              .to receive(:test_connection).and_return({ success: true })

            authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                               user: org_admin,
                               organization: organization,
                               params: { connector_type: provider, access_token: api_key }

            expect_created
            saved = fresh_project.project_connectors.find_by!(connector_type: provider)
            expect(saved).to have_attributes(status: 'testing', last_sync_at: nil)
            expect(AiUsageSyncJob).to have_received(:perform_async).with(organization.id, provider, saved.id)
          end

          it "returns 422 when #{provider} API key is invalid" do
            allow_any_instance_of(provider_class)
              .to receive(:test_connection).and_return({ success: false, error: 'Invalid API key' })

            authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                               user: org_admin,
                               organization: organization,
                               params: { connector_type: provider, access_token: 'bad-key' }

            expect_unprocessable
            expect(json_response[:errors][:access_token]).to include('Invalid API key')
          end

          it "does not keep a #{provider} connector row when API key is invalid" do
            allow_any_instance_of(provider_class)
              .to receive(:test_connection).and_return({ success: false, error: 'Invalid API key' })

            expect {
              authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                                 user: org_admin,
                                 organization: organization,
                                 params: { connector_type: provider, access_token: 'bad-key' }
            }.not_to change(ProjectConnector, :count)

            expect_unprocessable
            expect(ProjectConnector.find_by(project_id: fresh_project.id, connector_type: provider)).to be_nil
          end
        end
      end
    end

    it 'returns 404 for regular project members without fresh_project membership (project not visible via authorized_scope)' do
      authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                         user: project_member,
                         organization: organization,
                         params: { connector_type: 'openai', access_token: 'key' }

      expect_not_found
    end

    it 'returns 404 for non-members (project not visible via authorized_scope)' do
      authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                         user: non_member,
                         params: { connector_type: 'openai', access_token: 'key' }

      expect_not_found
    end

    it 'returns 422 when a connector of the same type already exists and is active' do
      # Create a pre-existing active connector on fresh_project
      create(:project_connector, project: fresh_project, connector_type: 'anthropic')

      authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                         user: org_admin,
                         organization: organization,
                         params: { connector_type: 'anthropic', access_token: 'key' }

      expect_unprocessable
    end

    it 'keeps an existing error-state connector in error with the new message when retry fails' do
      allow_any_instance_of(Oauth::AnthropicProvider)
        .to receive(:test_connection).and_return({ success: false, error: 'Still invalid' })

      error_connector = create(:project_connector, :with_error, project: fresh_project,
                                                                connector_type: 'anthropic',
                                                                is_active: false)

      expect {
        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'anthropic', access_token: 'bad-key' }
      }.not_to change(ProjectConnector, :count)

      expect_unprocessable
      expect(error_connector.reload.status).to eq('error')
      expect(error_connector.last_error).to eq('Still invalid')
    end

    it 'activates an existing error-state connector when retried with a valid key' do
      allow_any_instance_of(Oauth::AnthropicProvider)
        .to receive(:test_connection).and_return({ success: true })

      error_connector = create(:project_connector, :with_error, project: fresh_project,
                                                                connector_type: 'anthropic',
                                                                is_active: false)

      expect {
        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'anthropic', access_token: 'valid-key' }
      }.not_to change(ProjectConnector, :count)

      expect_created
      expect(error_connector.reload.is_active).to be true
      expect(error_connector.reload.status).to eq('testing')
      expect(error_connector.reload.last_error).to be_nil
    end

    it 'creates a connector.create audit log on success' do
      allow_any_instance_of(Oauth::AnthropicProvider)
        .to receive(:test_connection).and_return({ success: true })

      expect {
        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'anthropic', access_token: 'valid-key' }
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('connector.create')
      expect(log.actor).to eq(org_admin)
      expect(log.tracked_changes['connector_type']).to eq('anthropic')
    end

    context 'with multiple Slack connectors' do
      let(:valid_webhook_url)  { 'https://hooks.slack.com/services/T00000000/B00000000/EXAMPLE-WEBHOOK-SECRET' }
      let(:valid_webhook_url2) { 'https://hooks.slack.com/services/T00000001/B00000001/EXAMPLE-WEBHOOK-SECRET-2' }

      before do
        allow_any_instance_of(Oauth::SlackProvider)
          .to receive(:test_connection).and_return({ success: true })
      end

      it 'allows a second Slack connector on the same project' do
        create(:project_connector, :slack, project: fresh_project)

        expect {
          authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                             user: org_admin,
                             organization: organization,
                             params: { connector_type: 'slack', access_token: valid_webhook_url2,
                                       label: '#engineering' }
        }.to change(ProjectConnector, :count).by(1)

        expect_created
        expect(json_data[:connectorType]).to eq('slack')
      end

      it 'stores label on a Slack connector' do
        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'slack', access_token: valid_webhook_url,
                                     label: '#alerts' }

        expect_created
        expect(json_data[:label]).to eq('#alerts')
      end

      it 'still blocks a second anthropic connector' do
        create(:project_connector, :anthropic, project: fresh_project)

        allow_any_instance_of(Oauth::AnthropicProvider)
          .to receive(:test_connection).and_return({ success: true })

        authenticated_post "/api/v1/projects/#{fresh_project.id}/connectors",
                           user: org_admin,
                           organization: organization,
                           params: { connector_type: 'anthropic', access_token: 'key' }

        expect_unprocessable
        expect(json_response[:errors][:connector_type]).to include("already exists for this project")
      end
    end
  end

  describe 'PATCH /api/v1/projects/:project_id/connectors/:id' do
    it 'updates the connector as org admin' do
      authenticated_patch "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                          user: org_admin,
                          organization: organization,
                          params: { is_active: false }

      expect_success
      expect(json_data[:isActive]).to be false
    end

    it 'creates a connector.update audit log' do
      expect {
        authenticated_patch "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                            user: org_admin,
                            organization: organization,
                            params: { is_active: false }
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('connector.update')
      expect(log.actor).to eq(org_admin)
      expect(log.tracked_changes['before']).to include('is_active' => true)
      expect(log.tracked_changes['after']).to include('is_active' => false)
    end

    it 'updates the label on a Slack connector' do
      slack = create(:project_connector, :slack, project: project, label: '#alerts')

      authenticated_patch "/api/v1/projects/#{project.id}/connectors/#{slack.id}",
                          user: org_admin,
                          organization: organization,
                          params: { label: '#engineering' }

      expect_success
      expect(json_data[:label]).to eq('#engineering')
    end

    it 'returns 403 for regular project members' do
      authenticated_patch "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                          user: project_member,
                          organization: organization,
                          params: { is_active: false }

      expect_forbidden
    end
  end

  describe 'DELETE /api/v1/projects/:project_id/connectors/:id' do
    it 'deletes the connector as org admin' do
      authenticated_delete "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                           user: org_admin,
                           organization: organization

      expect_no_content
      expect(ProjectConnector.find_by(id: connector.id)).to be_nil
    end

    it 'creates a connector.delete audit log' do
      expect {
        authenticated_delete "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                             user: org_admin,
                             organization: organization
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('connector.delete')
      expect(log.actor).to eq(org_admin)
      expect(log.tracked_changes['connector_type']).to eq('anthropic')
    end

    it 'returns 403 for regular project members' do
      authenticated_delete "/api/v1/projects/#{project.id}/connectors/#{connector.id}",
                           user: project_member,
                           organization: organization

      expect_forbidden
    end
  end

  describe 'POST /api/v1/projects/:project_id/connectors/:id/test' do
    it 'sets connector status to testing before running the test' do
      allow_any_instance_of(Oauth::AnthropicProvider).to receive(:test_connection) do
        expect(connector.reload.status).to eq('testing')
        { success: true }
      end

      authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/test",
                         user: org_admin,
                         organization: organization

      expect_success
    end

    context 'when the connection succeeds' do
      before do
        allow_any_instance_of(Oauth::AnthropicProvider)
          .to receive(:test_connection).and_return({ success: true })
      end

      it 'returns success and marks connector as connected' do
        authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/test",
                           user: org_admin,
                           organization: organization

        expect_success
        expect(json_data[:success]).to be true
        expect(connector.reload.status).to eq('connected')
      end

      it 'creates a connector.test audit log with success: true' do
        expect {
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/test",
                             user: org_admin,
                             organization: organization
        }.to change(ProjectAuditLog, :count).by(1)

        log = ProjectAuditLog.last
        expect(log.action).to eq('connector.test')
        expect(log.actor).to eq(org_admin)
        expect(log.tracked_changes['success']).to be true
      end
    end

    context 'when the connection fails' do
      before do
        allow_any_instance_of(Oauth::AnthropicProvider)
          .to receive(:test_connection).and_return({ success: false, error: 'Unauthorized' })
      end

      it 'returns success with error details' do
        authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/test",
                           user: org_admin,
                           organization: organization

        expect_success
        expect(json_data[:success]).to be false
        expect(json_data[:error]).to eq('Unauthorized')
      end

      it 'persists the error in last_error' do
        authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/test",
                           user: org_admin,
                           organization: organization

        expect(connector.reload.last_error).to eq('Unauthorized')
        expect(connector.reload.status).to eq('error')
      end
    end

    it 'returns 403 for regular project members' do
      authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/test",
                         user: project_member,
                         organization: organization

      expect_forbidden
    end

    context 'with a Slack connector' do
      let(:slack_connector) { create(:project_connector, :slack, project: project) }
      let(:slack_provider) { instance_double(Oauth::SlackProvider) }

      before do
        allow(Oauth::BaseProvider).to receive(:for).and_return(slack_provider)
      end

      context 'when the Slack webhook responds with success' do
        before do
          allow(slack_provider).to receive(:test_connection).and_return({ success: true })
        end

        it 'returns 200 with success: true' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect_success
          expect(json_data[:success]).to be true
          expect(json_data[:message]).to eq('Connection successful')
        end

        it 'marks the connector as connected' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect(slack_connector.reload.status).to eq('connected')
          expect(slack_connector.reload.last_error).to be_nil
        end
      end

      context 'when the Slack webhook returns a non-2xx HTTP response' do
        before do
          allow(slack_provider).to receive(:test_connection)
            .and_return({ success: false, error: 'Slack webhook error (HTTP 403)' })
        end

        it 'returns 200 with success: false and the error message' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect_success
          expect(json_data[:success]).to be false
          expect(json_data[:error]).to eq('Slack webhook error (HTTP 403)')
        end

        it 'sets last_error and status to error on the connector' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect(slack_connector.reload.last_error).to eq('Slack webhook error (HTTP 403)')
          expect(slack_connector.reload.status).to eq('error')
        end
      end

      context 'when the webhook URL format is invalid' do
        before do
          allow(slack_provider).to receive(:test_connection)
            .and_return({ success: false, error: 'Invalid Slack webhook URL format' })
        end

        it 'returns 200 with success: false and the format error' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect_success
          expect(json_data[:success]).to be false
          expect(json_data[:error]).to eq('Invalid Slack webhook URL format')
        end

        it 'persists the format error in last_error' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect(slack_connector.reload.last_error).to eq('Invalid Slack webhook URL format')
          expect(slack_connector.reload.status).to eq('error')
        end
      end

      context 'when a network error occurs' do
        before do
          allow(slack_provider).to receive(:test_connection)
            .and_return({ success: false, error: 'Connection error: connection refused' })
        end

        it 'returns 200 with success: false and a connection error message' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect_success
          expect(json_data[:success]).to be false
          expect(json_data[:error]).to include('Connection error')
        end

        it 'persists the network error in last_error' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect(slack_connector.reload.last_error).to include('Connection error')
          expect(slack_connector.reload.status).to eq('error')
        end
      end

      context 'when an unexpected error occurs' do
        before do
          allow(slack_provider).to receive(:test_connection).and_raise(RuntimeError, 'unexpected failure')
        end

        it 'returns 200 with success: false and the error message' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect_success
          expect(json_data[:success]).to be false
          expect(json_data[:error]).to eq('unexpected failure')
        end

        it 'persists the error in last_error' do
          authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack_connector.id}/test",
                             user: org_admin,
                             organization: organization

          expect(slack_connector.reload.last_error).to eq('unexpected failure')
          expect(slack_connector.reload.status).to eq('error')
        end
      end
    end
  end

  describe 'POST /api/v1/projects/:project_id/connectors/:id/sync' do
    before { allow(AiUsageSyncJob).to receive(:perform_async) }

    it 'enqueues a usage sync for the connector and marks it syncing' do
      authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/sync",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(AiUsageSyncJob).to have_received(:perform_async).with(organization.id, 'anthropic', connector.id)
      expect(connector.reload.status).to eq('testing')
      expect(json_data[:status]).to eq('testing')
    end

    it 'marks a Slack connector synced without enqueuing a usage sync' do
      slack = create(:project_connector, :slack, project: project)

      authenticated_post "/api/v1/projects/#{project.id}/connectors/#{slack.id}/sync",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(AiUsageSyncJob).not_to have_received(:perform_async)
      expect(slack.reload.status).to eq('connected')
      expect(slack.last_sync_at).to be_present
    end

    it 'creates a connector.sync audit log' do
      expect {
        authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/sync",
                           user: org_admin,
                           organization: organization
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('connector.sync')
      expect(log.actor).to eq(org_admin)
      expect(log.tracked_changes['connector_type']).to eq('anthropic')
    end

    it 'returns 403 for regular project members' do
      authenticated_post "/api/v1/projects/#{project.id}/connectors/#{connector.id}/sync",
                         user: project_member,
                         organization: organization

      expect_forbidden
    end
  end

  describe 'POST /api/v1/projects/:project_id/connectors/sync_all' do
    let!(:connector_b) { create(:project_connector, project: project, connector_type: 'openai') }

    before { allow(AiUsageSyncJob).to receive(:perform_async) }

    it 'enqueues a usage sync per active project connector and returns them' do
      authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(json_data.map { |c| c[:id] }).to match_array([ connector.id, connector_b.id ])
      expect(json_data.map { |c| c[:status] }).to all(eq('testing'))
      expect(AiUsageSyncJob).to have_received(:perform_async).with(organization.id, 'anthropic', connector.id)
      expect(AiUsageSyncJob).to have_received(:perform_async).with(organization.id, 'openai', connector_b.id)
      expect(connector.reload.status).to eq('testing')
    end

    it 'creates a connector.sync audit log entry per connector' do
      expect {
        authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                           user: org_admin,
                           organization: organization
      }.to change(ProjectAuditLog, :count).by(2)

      logs = ProjectAuditLog.last(2)
      expect(logs.map(&:action)).to all(eq('connector.sync'))
      expect(logs.map(&:actor)).to all(eq(org_admin))
      expect(logs.map { |l| l.resource_id }).to match_array([ connector.id, connector_b.id ])
    end

    # The sync now hits the provider, so an errored connector gets a real retry: the job sets
    # it back to connected only if the provider accepts the key, otherwise it re-errors.
    it 'retries connectors in error status' do
      connector.update!(status: 'error', last_error: 'provider timeout', is_active: true)

      authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(json_data.map { |c| c[:id] }).to match_array([ connector.id, connector_b.id ])
      expect(AiUsageSyncJob).to have_received(:perform_async).with(organization.id, 'anthropic', connector.id)
    end

    it 'skips connectors in testing status without flipping them to connected' do
      connector.update!(status: 'testing', is_active: true)

      authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(json_data.map { |c| c[:id] }).to eq([ connector_b.id ])
      expect(connector.reload.status).to eq('testing')
    end

    it 'does not re-enqueue or audit a connector already in testing status' do
      connector.update!(status: 'testing', is_active: true)

      expect {
        authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                           user: org_admin,
                           organization: organization
      }.to change(ProjectAuditLog.where(action: 'connector.sync'), :count).by(1)

      expect(AiUsageSyncJob).not_to have_received(:perform_async).with(organization.id, 'anthropic', connector.id)
      expect(AiUsageSyncJob).to have_received(:perform_async).with(organization.id, 'openai', connector_b.id)
    end

    it 'returns an empty array without audit rows when every active connector is testing' do
      connector.update!(status: 'testing', is_active: true)
      connector_b.update!(status: 'testing', is_active: true)

      expect {
        authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                           user: org_admin,
                           organization: organization
      }.not_to change(ProjectAuditLog, :count)

      expect_success
      expect(json_data).to eq([])
      expect(AiUsageSyncJob).not_to have_received(:perform_async)
    end

    it 'still syncs and returns a connected Slack connector' do
      slack = create(:project_connector, :slack, project: project)

      authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(json_data.map { |c| c[:id] }).to include(slack.id)
      expect(slack.reload.status).to eq('connected')
      expect(slack.last_sync_at).to be_present
    end

    it 'returns an empty array when the project has no active connectors' do
      connector.update!(status: 'disconnected', is_active: false)
      connector_b.update!(status: 'disconnected', is_active: false)

      authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(json_data).to eq([])
    end

    it 'skips soft-disabled connectors and does not re-enable them' do
      connector.update!(is_active: false, status: 'connected', last_sync_at: 1.day.ago)
      previous_sync_at = connector.last_sync_at

      authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                         user: org_admin,
                         organization: organization

      expect_success
      expect(json_data.map { |c| c[:id] }).to eq([ connector_b.id ])
      expect(connector.reload.is_active).to be false
      expect(connector.last_sync_at).to be_within(1.second).of(previous_sync_at)
      expect(AiUsageSyncJob).not_to have_received(:perform_async).with(organization.id, 'anthropic', connector.id)
    end

    it 'returns 403 for regular project members' do
      authenticated_post "/api/v1/projects/#{project.id}/connectors/sync_all",
                         user: project_member,
                         organization: organization

      expect_forbidden
    end
  end

  # SECURITY: AIX-368 — BOLA cross-tenant access prevention
  context "when accessing another organization's project" do
    let(:org_b) { create(:organization) }
    let(:org_b_project) { create(:project, organization: org_b, owner: nil) }
    let!(:org_b_connector_resource) do
      create(:project_connector, project: org_b_project, connector_type: "openai")
    end

    it "returns 404 when listing connectors of another org's project" do
      authenticated_get "/api/v1/projects/#{org_b_project.id}/connectors", user: project_member

      expect_not_found
    end

    it "returns 404 when showing a connector from another org's project" do
      authenticated_get "/api/v1/projects/#{org_b_project.id}/connectors/#{org_b_connector_resource.id}",
                        user: project_member

      expect_not_found
    end

    it "returns 404 when syncing all connectors of another org's project" do
      authenticated_post "/api/v1/projects/#{org_b_project.id}/connectors/sync_all",
                         user: project_member

      expect_not_found
    end
  end

  describe 'GET /api/v1/projects/:project_id/connectors/otel_ingest_token' do
    let(:project_viewer) { create(:user) }
    let!(:otel) { create(:organization_connector, :otel, organization: organization) }

    before do
      create(:organization_membership, user: project_viewer, organization: organization, role: 'viewer')
      create(:project_membership, user: project_viewer, project: project, role: 'viewer')
    end

    def reveal(as:)
      authenticated_get "/api/v1/projects/#{project.id}/connectors/otel_ingest_token",
                        user: as,
                        organization: organization
    end

    it 'returns the token to a project owner' do
      reveal(as: org_admin)

      expect_success
      expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
    end

    it 'returns the token to an org owner with no project membership, audit-logged and uncached' do
      implicit_owner = create(:user)
      create(:organization_membership, user: implicit_owner, organization: organization, role: 'owner')

      expect { reveal(as: implicit_owner) }.to change(ProjectAuditLog, :count).by(1)

      expect_success
      expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
      expect(response.headers['Cache-Control']).to include('no-store')
      log = ProjectAuditLog.order(:created_at).last
      expect(log.action).to eq('connector.reveal_token')
      expect(log.actor_id).to eq(implicit_owner.id)
    end

    it 'returns the token to a project member' do
      reveal(as: project_member)

      expect_success
      expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
    end

    it 'refuses a project viewer, who must not get the token or an audit trail' do
      expect { reveal(as: project_viewer) }.not_to change(ProjectAuditLog, :count)

      expect_forbidden
      expect(response.body).not_to include(otel.plaintext_token)
    end

    it 'refuses an org member who is a project viewer (the reported combination)' do
      member_viewer = create(:user)
      create(:organization_membership, user: member_viewer, organization: organization, role: 'member')
      create(:project_membership, user: member_viewer, project: project, role: 'viewer')

      expect { reveal(as: member_viewer) }.not_to change(ProjectAuditLog, :count)

      expect_forbidden
      expect(response.body).not_to include(otel.plaintext_token)
    end

    it 'refuses a project row left behind after the user left the organization' do
      orphan = create(:user)
      create(:organization_membership, user: orphan, organization: organization, role: 'member')
      create(:project_membership, user: orphan, project: project, role: 'member')
      OrganizationMembership.find_by!(user: orphan, organization: organization).destroy!

      expect { reveal(as: orphan) }.not_to change(ProjectAuditLog, :count)

      expect(response).to have_http_status(:forbidden).or have_http_status(:not_found)
      expect(response.body).not_to include(otel.plaintext_token)
    end

    it 'returns the token to an org owner who has no project membership row' do
      rowless_owner = create(:user)
      create(:organization_membership, user: rowless_owner, organization: organization, role: 'owner')

      expect { reveal(as: rowless_owner) }.to change(ProjectAuditLog, :count).by(1)

      expect_success
      expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
    end

    it 'returns the token to an org owner who also has a project viewer row' do
      owner_viewer = create(:user)
      create(:organization_membership, user: owner_viewer, organization: organization, role: 'owner')
      create(:project_membership, user: owner_viewer, project: project, role: 'viewer')

      reveal(as: owner_viewer)

      expect_success
      expect(json_data[:ingestToken]).to eq(otel.plaintext_token)
    end

    it 'refuses a non-member (project not visible via authorized_scope)' do
      authenticated_get "/api/v1/projects/#{project.id}/connectors/otel_ingest_token",
                        user: non_member

      expect_not_found
      expect(response.body).not_to include(otel.plaintext_token)
    end

    it 'must not be cached' do
      reveal(as: org_admin)

      expect(response.headers['Cache-Control']).to include('no-store')
    end

    it 'writes a project audit log naming the actor, without the token itself' do
      expect { reveal(as: project_member) }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.order(:created_at).last
      expect(log.action).to eq('connector.reveal_token')
      expect(log.actor_id).to eq(project_member.id)
      expect(log.resource_id).to eq(otel.id)
      expect(log.to_json).not_to include(otel.plaintext_token)
    end

    it 'does not hand the token out when the audit entry could not be written' do
      allow(ProjectAuditLog).to receive(:log).and_return(nil)

      reveal(as: org_admin)

      expect(response).to have_http_status(:service_unavailable)
      expect(response.body).not_to include(otel.plaintext_token)
    end

    it 'reports token_not_retrievable when the organization has no OTLP connector' do
      otel.destroy!

      expect { reveal(as: org_admin) }.not_to change(ProjectAuditLog, :count)

      expect(response).to have_http_status(:not_found)
      expect(json_response[:code]).to eq('token_not_retrievable')
    end

    it 'reports token_not_retrievable when no readable copy is stored' do
      otel.update_columns(access_token: nil)

      expect { reveal(as: org_admin) }.not_to change(ProjectAuditLog, :count)

      expect(response).to have_http_status(:not_found)
      expect(json_response[:code]).to eq('token_not_retrievable')
    end

    it 'is refused without authentication' do
      get "/api/v1/projects/#{project.id}/connectors/otel_ingest_token"

      expect_unauthorized
    end
  end

  describe 'GET /api/v1/projects/:project_id/connectors/otel_status' do
    let(:project_viewer) { create(:user) }

    before do
      create(:organization_membership, user: project_viewer, organization: organization, role: 'viewer')
      create(:project_membership, user: project_viewer, project: project, role: 'viewer')
    end

    def status_for(user)
      authenticated_get "/api/v1/projects/#{project.id}/connectors/otel_status",
                        user: user,
                        organization: organization
    end

    context 'with a connected org OTLP connector' do
      let!(:otel) { create(:organization_connector, :otel, organization: organization) }

      it 'returns true to owner, member and viewer' do
        [ org_admin, project_member, project_viewer ].each do |user|
          status_for(user)

          expect_success
          expect(json_data[:connected]).to be(true)
        end
      end

      it 'exposes only the boolean, never a token or connector details' do
        status_for(project_member)

        expect(json_data.keys).to eq([ :connected ])
        expect(response.body).not_to include(otel.plaintext_token.to_s)
      end

      it 'must not be cached' do
        status_for(project_member)

        expect(response.headers['Cache-Control']).to include('no-store')
      end

      it 'returns 404 to a non-member' do
        authenticated_get "/api/v1/projects/#{project.id}/connectors/otel_status", user: non_member

        expect_not_found
      end

      it 'is refused without authentication' do
        get "/api/v1/projects/#{project.id}/connectors/otel_status"

        expect_unauthorized
      end
    end

    it 'returns false when the org has no OTLP connector' do
      status_for(project_member)

      expect_success
      expect(json_data[:connected]).to be(false)
    end

    %w[error testing disconnected].each do |status|
      it "returns false when the OTLP connector status is #{status}" do
        create(:organization_connector, :otel, organization: organization, status: status)

        status_for(project_member)

        expect_success
        expect(json_data[:connected]).to be(false)
      end
    end

    it 'returns false for an org connector of another type' do
      create(:organization_connector, :bedrock, organization: organization)

      status_for(project_member)

      expect(json_data[:connected]).to be(false)
    end

    it 'returns false, not 500, for a personal project without an organization' do
      personal = create(:project, owner: project_member, organization: nil)

      authenticated_get "/api/v1/projects/#{personal.id}/connectors/otel_status", user: project_member

      expect_success
      expect(json_data[:connected]).to be(false)
    end

    it 'returns true to an org owner who is not a project member' do
      create(:organization_connector, :otel, organization: organization)

      status_for(org_admin)

      expect_success
      expect(json_data[:connected]).to be(true)
    end
  end
end
