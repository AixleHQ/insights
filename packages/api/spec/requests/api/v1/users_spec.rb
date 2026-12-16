# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Users', type: :request do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }

  describe 'GET /api/v1/users/me' do
    it 'returns the current user' do
      authenticated_get '/api/v1/users/me', user: user

      expect_success
      expect(json_data[:id]).to eq(user.id)
      expect(json_data[:email]).to eq(user.email)
    end

    it 'includes settings hash in response' do
      create(:user_setting, user: user, key: 'theme', value: 'dark')

      authenticated_get '/api/v1/users/me', user: user

      expect_success
      expect(json_data[:settings]).to eq({ theme: 'dark' })
    end

    it 'returns empty settings hash when user has no settings' do
      authenticated_get '/api/v1/users/me', user: user

      expect_success
      expect(json_data[:settings]).to eq({})
    end

    it 'returns unauthorized without authentication' do
      get '/api/v1/users/me'

      expect_unauthorized
    end
  end

  describe 'PATCH /api/v1/users/me' do
    it 'updates the current user' do
      authenticated_patch '/api/v1/users/me', user: user, params: { name: 'New Name' }

      expect_success
      expect(json_data[:name]).to eq('New Name')
      expect(user.reload.name).to eq('New Name')
    end

    it 'updates the avatar_url' do
      authenticated_patch '/api/v1/users/me', user: user, params: { avatar_url: 'https://example.com/avatar.png' }

      expect_success
      expect(json_data[:avatarUrl]).to eq('https://example.com/avatar.png')
      expect(user.reload.avatar_url).to eq('https://example.com/avatar.png')
    end

    it 'updates name and avatar_url together' do
      authenticated_patch '/api/v1/users/me', user: user, params: { name: 'New Name', avatar_url: 'https://example.com/avatar.png' }

      expect_success
      expect(json_data[:name]).to eq('New Name')
      expect(json_data[:avatarUrl]).to eq('https://example.com/avatar.png')
    end

    it 'does not allow updating email directly' do
      old_email = user.email
      authenticated_patch '/api/v1/users/me', user: user, params: { email: 'new@example.com' }

      expect_success
      expect(user.reload.email).to eq(old_email)
    end
  end

  describe 'GET /api/v1/users/me/organizations' do
    let!(:organization) { create(:organization) }
    let!(:membership) { create(:organization_membership, user: user, organization: organization) }

    it 'returns the user organizations' do
      authenticated_get '/api/v1/users/me/organizations', user: user

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:id]).to eq(organization.id)
      expect(json_data.first[:timezone]).to eq('UTC')
    end

    it 'returns organizations for an owner with their user_role (staging §3.6 regression)' do
      owner = create(:user)
      owned_org = create(:organization)
      create(:organization_membership, user: owner, organization: owned_org, role: 'owner')

      authenticated_get '/api/v1/users/me/organizations', user: owner

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:id]).to eq(owned_org.id)
      expect(json_data.first[:userRole]).to eq('owner')
    end

    context 'when user has inactive organizations' do
      let!(:inactive_org) { create(:organization, :inactive) }
      let!(:inactive_membership) { create(:organization_membership, user: user, organization: inactive_org) }

      it 'omits inactive organizations from the list' do
        authenticated_get '/api/v1/users/me/organizations', user: user

        expect_success
        returned_ids = json_data.map { |o| o[:id] }
        expect(returned_ids).not_to include(inactive_org.id)
      end

      it 'sets meta.has_inactive_organizations to true when only inactive orgs exist' do
        # remove membership from active org set up in outer let block
        membership.destroy

        authenticated_get '/api/v1/users/me/organizations', user: user

        expect_success
        expect(json_data).to be_empty
        expect(json_response.dig(:meta, :has_inactive_organizations)).to eq(true)
      end

      it 'sets meta.has_inactive_organizations to false when at least one active org exists' do
        authenticated_get '/api/v1/users/me/organizations', user: user

        expect_success
        expect(json_response.dig(:meta, :has_inactive_organizations)).to eq(false)
      end
    end
  end

  describe 'PATCH /api/v1/users/me/organizations/:id/welcome' do
    let!(:organization) { create(:organization) }
    let!(:membership) { create(:organization_membership, user: user, organization: organization) }

    it 'sets welcomed_at on the membership' do
      expect(membership.welcomed_at).to be_nil

      authenticated_patch "/api/v1/users/me/organizations/#{organization.id}/welcome", user: user

      expect_success
      expect(json_data[:id]).to eq(organization.id)
      expect(json_data[:welcomedAt]).to be_present
      expect(membership.reload.welcomed_at).to be_present
    end

    it 'is idempotent — a second call does not change the already-set timestamp' do
      authenticated_patch "/api/v1/users/me/organizations/#{organization.id}/welcome", user: user
      first_welcomed_at = membership.reload.welcomed_at

      authenticated_patch "/api/v1/users/me/organizations/#{organization.id}/welcome", user: user

      expect_success
      expect(membership.reload.welcomed_at).to eq(first_welcomed_at)
    end

    it 'no-ops with no content when the user is not a member of the organization' do
      other_organization = create(:organization)

      authenticated_patch "/api/v1/users/me/organizations/#{other_organization.id}/welcome", user: user

      expect(response).to have_http_status(:no_content)
    end

    it 'returns unauthorized without authentication' do
      patch "/api/v1/users/me/organizations/#{organization.id}/welcome"

      expect_unauthorized
    end
  end

  describe 'PATCH /api/v1/users/me/organizations/welcome' do
    let!(:org_a) { create(:organization) }
    let!(:org_b) { create(:organization) }
    let!(:already_welcomed_org) { create(:organization) }
    let!(:membership_a) { create(:organization_membership, user: user, organization: org_a) }
    let!(:membership_b) { create(:organization_membership, user: user, organization: org_b) }
    let!(:already_welcomed_membership) do
      create(:organization_membership, user: user, organization: already_welcomed_org, welcomed_at: 1.day.ago)
    end

    it 'sets welcomed_at on every unwelcomed membership in a single request' do
      expect(membership_a.welcomed_at).to be_nil
      expect(membership_b.welcomed_at).to be_nil

      authenticated_patch '/api/v1/users/me/organizations/welcome', user: user

      expect_success
      expect(json_data[:welcomedAt]).to be_present
      expect(membership_a.reload.welcomed_at).to be_present
      expect(membership_b.reload.welcomed_at).to be_present
    end

    it 'does not change a membership that was already welcomed' do
      original_welcomed_at = already_welcomed_membership.welcomed_at

      authenticated_patch '/api/v1/users/me/organizations/welcome', user: user

      expect_success
      expect(already_welcomed_membership.reload.welcomed_at).to be_within(1.second).of(original_welcomed_at)
    end

    it 'is idempotent — a second call does not change already-set timestamps' do
      authenticated_patch '/api/v1/users/me/organizations/welcome', user: user
      first_welcomed_at = membership_a.reload.welcomed_at

      authenticated_patch '/api/v1/users/me/organizations/welcome', user: user

      expect_success
      expect(membership_a.reload.welcomed_at).to eq(first_welcomed_at)
    end

    it 'no-ops successfully when the user has no unwelcomed memberships' do
      membership_a.update!(welcomed_at: Time.current)
      membership_b.update!(welcomed_at: Time.current)

      authenticated_patch '/api/v1/users/me/organizations/welcome', user: user

      expect_success
    end

    it 'returns unauthorized without authentication' do
      patch '/api/v1/users/me/organizations/welcome'

      expect_unauthorized
    end
  end

  describe 'GET /api/v1/users/me/tool_accounts' do
    let(:organization) { create(:organization) }
    let!(:membership) { create(:organization_membership, user: user, organization: organization) }

    it 'returns bad request without organization header' do
      authenticated_get '/api/v1/users/me/tool_accounts', user: user

      expect_bad_request
    end

    it 'returns forbidden when organization is not accessible' do
      other_org = create(:organization)

      authenticated_get '/api/v1/users/me/tool_accounts', user: user, organization: other_org

      expect_forbidden
    end

    it 'returns unauthorized without authentication' do
      get '/api/v1/users/me/tool_accounts', headers: { 'X-Organization-ID' => organization.id }

      expect_unauthorized
    end

    context 'with organization header' do
      before do
        create(:user_tool_account, organization_membership: membership, tool_name: 'claude_code')
        create(:user_tool_account, :cursor, organization_membership: membership)
        create(:user_tool_account, :github_copilot, organization_membership: membership)
      end

      it 'returns only ingest-capable tool accounts for the current membership' do
        authenticated_get '/api/v1/users/me/tool_accounts', user: user, organization: organization

        expect_success
        names = json_data.map { |row| row[:toolName] }
        expect(names).to contain_exactly('claude_code', 'cursor')
      end

      it 'does not return another user ingest account in the same organization' do
        other_membership = create(:organization_membership, user: other_user, organization: organization)
        create(:user_tool_account, organization_membership: other_membership, tool_name: 'claude_code')

        authenticated_get '/api/v1/users/me/tool_accounts', user: user, organization: organization

        expect_success
        account_ids = json_data.map { |row| row[:id] }
        expect(account_ids).to match_array(membership.user_tool_accounts.where(tool_name: UserToolAccount::INGEST_TOOLS).pluck(:id))
      end

      it 'does not expose token fields in list payload' do
        authenticated_get '/api/v1/users/me/tool_accounts', user: user, organization: organization

        expect_success
        forbidden_keys = %i[ingestToken accessToken refreshToken tokenHash access_token]
        json_data.each do |row|
          expect(row.keys & forbidden_keys).to be_empty
        end
      end

      it 'returns lastUsedAt from the latest matching tool event' do
        create(:tool_event, user: user, organization: organization, tool_name: 'claude_code', occurred_at: 3.days.ago)
        create(:tool_event, user: user, organization: organization, tool_name: 'claude_code', occurred_at: 1.day.ago)

        authenticated_get '/api/v1/users/me/tool_accounts', user: user, organization: organization

        expect_success
        claude = json_data.find { |r| r[:toolName] == 'claude_code' }
        expect(Time.zone.parse(claude[:lastUsedAt])).to be_within(2.seconds).of(1.day.ago)
      end

      it 'does not attribute another user tool events to lastUsedAt' do
        other = create(:user)
        create(:organization_membership, user: other, organization: organization)
        create(:tool_event, user: other, organization: organization, tool_name: 'claude_code', occurred_at: Time.current)

        authenticated_get '/api/v1/users/me/tool_accounts', user: user, organization: organization

        expect_success
        claude = json_data.find { |r| r[:toolName] == 'claude_code' }
        expect(claude[:lastUsedAt]).to be_nil
      end

      it 'scopes lastUsedAt to the current organization' do
        create(:tool_event, user: user, organization: organization, tool_name: 'claude_code', occurred_at: 1.hour.ago)

        other_org = create(:organization)
        create(:organization_membership, user: user, organization: other_org)
        create(:tool_event, user: user, organization: other_org, tool_name: 'claude_code', occurred_at: 10.seconds.ago)

        authenticated_get '/api/v1/users/me/tool_accounts', user: user, organization: organization

        expect_success
        claude = json_data.find { |r| r[:toolName] == 'claude_code' }
        expect(Time.zone.parse(claude[:lastUsedAt])).to be_within(2.seconds).of(1.hour.ago)
      end
    end
  end

  describe 'GET /api/v1/users/me/tool_status' do
    let(:organization) { create(:organization) }
    let!(:membership) { create(:organization_membership, user: user, organization: organization) }
    let(:tools) { %w[claude_code cursor codex gemini_cli kiro] }

    it 'returns bad request without organization header' do
      authenticated_get '/api/v1/users/me/tool_status', user: user

      expect_bad_request
    end

    it 'returns forbidden when organization is not accessible' do
      authenticated_get '/api/v1/users/me/tool_status', user: user, organization: create(:organization)

      expect_forbidden
    end

    it 'returns unauthorized without authentication' do
      get '/api/v1/users/me/tool_status', headers: { 'X-Organization-ID' => organization.id }

      expect_unauthorized
    end

    it 'returns the five supported tools in order with null state when nothing is set up' do
      authenticated_get '/api/v1/users/me/tool_status', user: user, organization: organization

      expect_success
      expect(json_data.map { |r| r[:toolName] }).to eq(tools)
      expect(json_data.map { |r| r[:displayName] }).to eq([ 'Claude Code', 'Cursor', 'Codex', 'Gemini CLI', 'Kiro' ])
      expect(json_data.map { |r| r[:accountState] }).to all(be_nil)
      expect(json_data.map { |r| r[:lastEventAt] }).to all(be_nil)
    end

    it 'returns lastEventAt per tool, including tools without an account row (Kiro)' do
      create(:tool_event, user: user, organization: organization, tool_name: 'codex', occurred_at: 3.hours.ago)
      create(:tool_event, user: user, organization: organization, tool_name: 'codex', occurred_at: 20.minutes.ago)
      create(:tool_event, user: user, organization: organization, tool_name: 'kiro', occurred_at: 1.day.ago)

      authenticated_get '/api/v1/users/me/tool_status', user: user, organization: organization

      expect_success
      by_tool = json_data.index_by { |r| r[:toolName] }
      expect(Time.zone.parse(by_tool['codex'][:lastEventAt])).to be_within(2.seconds).of(20.minutes.ago)
      expect(Time.zone.parse(by_tool['kiro'][:lastEventAt])).to be_within(2.seconds).of(1.day.ago)
      expect(by_tool['cursor'][:lastEventAt]).to be_nil
    end

    it 'returns accountState for an account row without events' do
      account = create(:user_tool_account, organization_membership: membership, tool_name: 'claude_code')

      authenticated_get '/api/v1/users/me/tool_status', user: user, organization: organization

      expect_success
      claude = json_data.find { |r| r[:toolName] == 'claude_code' }
      expect(claude[:accountState]).to eq(account.connection_state)
      expect(claude[:lastEventAt]).to be_nil
    end

    it 'does not count another user or another organization events' do
      other = create(:user)
      create(:organization_membership, user: other, organization: organization)
      create(:tool_event, user: other, organization: organization, tool_name: 'cursor', occurred_at: 1.minute.ago)
      other_org = create(:organization)
      create(:organization_membership, user: user, organization: other_org)
      create(:tool_event, user: user, organization: other_org, tool_name: 'cursor', occurred_at: 1.minute.ago)

      authenticated_get '/api/v1/users/me/tool_status', user: user, organization: organization

      expect_success
      expect(json_data.find { |r| r[:toolName] == 'cursor' }[:lastEventAt]).to be_nil
    end

    it 'does not expose token fields' do
      create(:user_tool_account, organization_membership: membership, tool_name: 'claude_code')

      authenticated_get '/api/v1/users/me/tool_status', user: user, organization: organization

      expect_success
      forbidden_keys = %i[ingestToken accessToken refreshToken tokenHash access_token]
      json_data.each { |row| expect(row.keys & forbidden_keys).to be_empty }
    end
  end

  describe 'GET /api/v1/users/me/settings' do
    let!(:setting) { create(:user_setting, user: user, key: 'theme', value: 'dark') }

    it 'returns user settings' do
      authenticated_get '/api/v1/users/me/settings', user: user

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:key]).to eq('theme')
      expect(json_data.first[:value]).to eq('dark')
    end
  end

  describe 'PUT /api/v1/users/me/settings/:key' do
    it 'creates a new setting' do
      authenticated_put '/api/v1/users/me/settings/theme', user: user, params: { value: 'light' }

      expect_success
      expect(json_data[:key]).to eq('theme')
      expect(json_data[:value]).to eq('light')
    end

    it 'updates an existing setting' do
      create(:user_setting, user: user, key: 'theme', value: 'dark')

      authenticated_put '/api/v1/users/me/settings/theme', user: user, params: { value: 'light' }

      expect_success
      expect(json_data[:value]).to eq('light')
    end

    context 'theme validation' do
      it 'accepts valid theme values' do
        %w[light dark system].each do |theme|
          authenticated_put '/api/v1/users/me/settings/theme', user: user, params: { value: theme }

          expect_success
          expect(json_data[:value]).to eq(theme)
        end
      end

      it 'rejects invalid theme values' do
        authenticated_put '/api/v1/users/me/settings/theme', user: user, params: { value: 'purple' }

        expect_unprocessable
        expect(json_response[:errors][:value]).to include('must be one of: light, dark, system')
      end
    end

    context 'default_org_id validation' do
      let!(:org) { create(:organization) }
      let!(:_membership) { create(:organization_membership, user: user, organization: org) }
      let!(:other_org) { create(:organization) }

      it 'accepts an org the user belongs to' do
        authenticated_put '/api/v1/users/me/settings/default_org_id', user: user, params: { value: org.id }

        expect_success
        expect(json_data[:value]).to eq(org.id)
      end

      it 'rejects an org the user does not belong to' do
        authenticated_put '/api/v1/users/me/settings/default_org_id', user: user, params: { value: other_org.id }

        expect_unprocessable
        expect(json_response[:errors][:value]).to include('must be a valid organization you belong to')
      end
    end

    context 'notification key validation' do
      %w[notify_in_app_risk notify_in_app_cost notify_email_digest notify_email_alerts].each do |key|
        it "accepts true for #{key}" do
          authenticated_put "/api/v1/users/me/settings/#{key}", user: user, params: { value: 'true' }

          expect_success
          expect(json_data[:value]).to eq('true')
        end

        it "accepts false for #{key}" do
          authenticated_put "/api/v1/users/me/settings/#{key}", user: user, params: { value: 'false' }

          expect_success
          expect(json_data[:value]).to eq('false')
        end

        it "rejects invalid value for #{key}" do
          authenticated_put "/api/v1/users/me/settings/#{key}", user: user, params: { value: 'yes' }

          expect_unprocessable
          expect(json_response[:errors][:value]).to include('must be true or false')
        end
      end
    end
  end

  describe 'DELETE /api/v1/users/me/settings/:key' do
    let!(:setting) { create(:user_setting, user: user, key: 'theme', value: 'dark') }

    it 'deletes the setting' do
      authenticated_delete '/api/v1/users/me/settings/theme', user: user

      expect_no_content
      expect(user.user_settings.find_by(key: 'theme')).to be_nil
    end

    it 'returns 404 for non-existent setting' do
      authenticated_delete '/api/v1/users/me/settings/nonexistent', user: user

      expect_not_found
    end
  end

  describe 'POST /api/v1/users/me/stop_impersonation' do
    let(:admin) { create(:user, global_admin: true) }
    let!(:organization) { create(:organization) }
    let!(:membership) { create(:organization_membership, user: user, organization: organization) }

    context 'when in impersonation mode' do
      it 'logs impersonation.ended and returns success' do
        expect {
          impersonated_post '/api/v1/users/me/stop_impersonation',
                           user: user,
                           impersonator: admin
        }.to change(OrganizationAuditLog, :count).by(1)

        expect_success
        expect(json_data[:success]).to be true

        log = OrganizationAuditLog.last
        expect(log.action).to eq('impersonation.ended')
        expect(log.actor_id).to eq(admin.id)
        expect(log.organization_id).to eq(organization.id)
        expect(log.resource_type).to eq('User')
        expect(log.resource_id).to eq(user.id)
      end

      it 'logs to all organizations the user belongs to' do
        other_org = create(:organization)
        create(:organization_membership, user: user, organization: other_org)

        expect {
          impersonated_post '/api/v1/users/me/stop_impersonation',
                           user: user,
                           impersonator: admin
        }.to change(OrganizationAuditLog, :count).by(2)
      end

      it 'logs impersonation.ended to each project the user belongs to' do
        project = create(:project, organization: organization)
        create(:project_membership, user: user, project: project, role: 'member')

        expect {
          impersonated_post '/api/v1/users/me/stop_impersonation',
                           user: user,
                           impersonator: admin
        }.to change(ProjectAuditLog, :count).by(1)

        log = ProjectAuditLog.last
        expect(log.action).to eq('impersonation.ended')
        expect(log.project).to eq(project)
        expect(log.actor).to eq(admin)
        expect(log.resource_type).to eq('User')
        expect(log.resource_id).to eq(user.id)
      end
    end

    context 'when not in impersonation mode' do
      it 'returns bad request' do
        authenticated_post '/api/v1/users/me/stop_impersonation', user: user

        expect_bad_request
        expect(json_response[:error]).to eq('Not in impersonation mode')
      end
    end

    context 'token revocation' do
      let(:jti) { SecureRandom.uuid }

      after { REDIS.del("impersonation:jti:#{jti}") }

      it 'adds the jti to the Redis blocklist' do
        impersonated_post_with_jti '/api/v1/users/me/stop_impersonation',
                                   user: user,
                                   impersonator: admin,
                                   jti: jti

        expect_success
        expect(ImpersonationService.revoked?(jti)).to be true
      end
    end

    context 'when claims are missing jti' do
      it 'returns unprocessable_content' do
        # Uses the special test-impersonation-nojti- token which the TestJwtAuthMiddleware
        # sets jwt.impersonation = true but omits the jti claim.
        headers = {
          'Authorization' => "Bearer test-impersonation-nojti-#{user.id}-by-#{admin.id}",
          'Content-Type' => 'application/json'
        }
        post '/api/v1/users/me/stop_impersonation', headers: headers

        expect(response).to have_http_status(:unprocessable_content)
        expect(json_response[:error]).to eq('Token missing jti claim')
      end
    end
  end
end
