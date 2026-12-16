# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Organizations', type: :request do
  let(:user) { create(:user) }
  let(:admin_user) { create(:user, :global_admin) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: 'owner') }

  describe 'GET /api/v1/organizations' do
    it 'returns organizations the user is a member of' do
      other_org = create(:organization)

      authenticated_get '/api/v1/organizations', user: user

      expect_success
      expect(json_data.map { |o| o[:id] }).to include(organization.id)
      expect(json_data.map { |o| o[:id] }).not_to include(other_org.id)
    end

    it 'omits inactive organizations the user belongs to' do
      inactive_org = create(:organization, :inactive)
      create(:organization_membership, user: user, organization: inactive_org, role: 'member')

      authenticated_get '/api/v1/organizations', user: user

      expect_success
      ids = json_data.map { |o| o[:id] }
      expect(ids).to include(organization.id)
      expect(ids).not_to include(inactive_org.id)
    end

    context 'as global admin' do
      it 'returns all active organizations' do
        other_org = create(:organization)
        inactive_org = create(:organization, :inactive)

        authenticated_get '/api/v1/organizations', user: admin_user

        expect_success
        ids = json_data.map { |o| o[:id] }
        expect(ids).to include(organization.id)
        expect(ids).to include(other_org.id)
        expect(ids).not_to include(inactive_org.id)
      end
    end
  end

  describe 'GET /api/v1/organizations/:id' do
    it 'returns the organization' do
      authenticated_get "/api/v1/organizations/#{organization.id}", user: user

      expect_success
      expect(json_data[:id]).to eq(organization.id)
      expect(json_data[:name]).to eq(organization.name)
    end

    it 'returns 404 for non-members (organization not visible via authorized_scope)' do
      non_member = create(:user)

      authenticated_get "/api/v1/organizations/#{organization.id}", user: non_member

      expect_not_found
    end

    context 'when organization is inactive and no X-Organization-ID header sent' do
      let(:inactive_org) { create(:organization, :inactive) }
      let!(:inactive_membership) { create(:organization_membership, user: user, organization: inactive_org, role: 'owner') }

      it 'returns 403' do
        # Deliberately do NOT pass organization: keyword so no X-Organization-ID header
        authenticated_get "/api/v1/organizations/#{inactive_org.id}", user: user

        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe 'Inactive org header gate (X-Organization-ID)' do
    let(:inactive_org) { create(:organization, :inactive) }
    let!(:inactive_membership) { create(:organization_membership, user: user, organization: inactive_org, role: 'owner') }

    it 'returns 403 when X-Organization-ID points to an inactive org' do
      authenticated_get "/api/v1/organizations/#{inactive_org.id}", user: user, organization: inactive_org

      expect(response).to have_http_status(:forbidden)
      expect(json_response[:error]).to match(/inactive/i)
    end
  end

  describe 'Inactive org path gate via project' do
    let(:inactive_org) { create(:organization, :inactive) }
    let!(:inactive_membership) { create(:organization_membership, user: user, organization: inactive_org, role: 'owner') }
    let!(:project) { create(:project, organization: inactive_org) }
    let!(:project_membership) { create(:project_membership, user: user, project: project, role: 'owner') }

    it 'returns 403 when accessing a project under an inactive org' do
      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'POST /api/v1/organizations' do
    it 'returns 403 for a normal user and creates nothing' do
      expect do
        authenticated_post '/api/v1/organizations', user: user, params: { name: 'New Org', description: 'Test' }
      end.not_to change(Organization, :count)

      expect_forbidden
    end

    it 'returns 403 when the user only has inactive memberships' do
      only_inactive_user = create(:user)
      inactive_org = create(:organization, :inactive)
      create(:organization_membership, user: only_inactive_user, organization: inactive_org, role: 'member')

      expect do
        authenticated_post '/api/v1/organizations',
                           user: only_inactive_user,
                           params: { name: 'Fresh Org', description: 'After inactive' }
      end.not_to change(Organization, :count)

      expect_forbidden
    end

    it 'lets a global admin create an organization and become its owner' do
      admin = create(:user, :global_admin)

      authenticated_post '/api/v1/organizations', user: admin, params: { name: 'New Org', description: 'Test' }

      expect_created
      expect(json_data[:name]).to eq('New Org')
      expect(json_data[:isActive]).to eq(true)
      new_org = Organization.find(json_data[:id])
      expect(new_org.organization_memberships.find_by(user: admin).role).to eq('owner')
    end
  end

  describe 'GET /api/v1/organizations/:id/model_pricing' do
    it 'returns 403 when the organization is inactive' do
      inactive_org = create(:organization, :inactive)
      create(:organization_membership, user: user, organization: inactive_org, role: 'owner')

      authenticated_get "/api/v1/organizations/#{inactive_org.id}/model_pricing", user: user

      expect(response).to have_http_status(:forbidden)
      expect(json_response[:error]).to match(/inactive/i)
    end
  end

  describe 'PATCH /api/v1/organizations/:id' do
    it 'updates the organization as admin' do
      authenticated_patch "/api/v1/organizations/#{organization.id}", user: user, params: { name: 'Updated Name' }

      expect_success
      expect(json_data[:name]).to eq('Updated Name')
    end

    it 'returns 403 for non-admins' do
      member = create(:user)
      create(:organization_membership, user: member, organization: organization, role: 'member')

      authenticated_patch "/api/v1/organizations/#{organization.id}", user: member, params: { name: 'Updated Name' }

      expect_forbidden
    end
  end

  describe 'DELETE /api/v1/organizations/:id' do
    it 'deletes the organization as owner' do
      authenticated_delete "/api/v1/organizations/#{organization.id}", user: user

      expect_no_content
      expect(Organization.find_by(id: organization.id)).to be_nil
    end

    it 'returns 403 for members' do
      member = create(:user)
      create(:organization_membership, user: member, organization: organization, role: 'member')

      authenticated_delete "/api/v1/organizations/#{organization.id}", user: member

      expect_forbidden
    end
  end

  describe 'GET /api/v1/organizations/:id/retention_policy' do
    it 'returns the retention policy' do
      # Organization creates a default retention policy after_create
      authenticated_get "/api/v1/organizations/#{organization.id}/retention_policy", user: user

      expect_success
      expect(json_data[:organizationId]).to eq(organization.id)
    end
  end

  describe 'PATCH /api/v1/organizations/:id/retention_policy' do
    it 'updates the retention policy' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { raw_event_ttl: '48_hours', tool_events_retention: '90_days' }

      expect_success
      expect(json_data[:rawEventTtl]).to eq('48_hours')
      expect(json_data[:toolEventsRetention]).to eq('90_days')
    end

    it 'returns the full policy in camelCase' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { raw_event_ttl: '6_hours' }

      expect_success
      expect(json_data).to have_key(:rawEventTtl)
      expect(json_data).to have_key(:toolEventsRetention)
      expect(json_data).to have_key(:hourlyAggregateRetention)
      expect(json_data).to have_key(:dailyAggregateRetention)
    end

    it 'returns 422 for an invalid raw_event_ttl value' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { raw_event_ttl: '1_year' }

      expect_unprocessable
      expect(json_response[:errors]).to have_key(:raw_event_ttl)
    end

    it 'returns 422 for an invalid tool_events_retention value' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { tool_events_retention: '7_days' }

      expect_unprocessable
      expect(json_response[:errors]).to have_key(:tool_events_retention)
    end

    it 'returns 422 for an invalid hourly_aggregate_retention value' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { hourly_aggregate_retention: '30_days' }

      expect_unprocessable
      expect(json_response[:errors]).to have_key(:hourly_aggregate_retention)
    end

    it 'returns 422 for an invalid daily_aggregate_retention value' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { daily_aggregate_retention: '90_days' }

      expect_unprocessable
      expect(json_response[:errors]).to have_key(:daily_aggregate_retention)
    end

    it 'does not update when an invalid value is submitted' do
      original_ttl = organization.retention_policy.raw_event_ttl

      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { raw_event_ttl: 'bogus_value' }

      expect_unprocessable
      expect(organization.retention_policy.reload.raw_event_ttl).to eq(original_ttl)
    end

    it 'returns 403 for non-admins' do
      member = create(:user)
      create(:organization_membership, user: member, organization: organization, role: 'member')

      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: member,
                          params: { raw_event_ttl: '6_hours' }

      expect_forbidden
    end

    it 'persists cost_threshold_cents and token_threshold alert fields' do
      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { cost_threshold_cents: 500, token_threshold: 100_000, alert_enabled: true }

      expect_success
      expect(json_data[:costThresholdCents]).to eq(500)
      expect(json_data[:tokenThreshold]).to eq(100_000)
      expect(json_data[:alertEnabled]).to be true
      expect(organization.retention_policy.reload.cost_threshold_cents).to eq(500)
    end

    it 'creates alert.update audit log when alert thresholds change' do
      expect {
        authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                            user: user,
                            params: { cost_threshold_cents: 500, alert_enabled: true }
      }.to change(OrganizationAuditLog, :count).by(1)

      expect(OrganizationAuditLog.last.action).to eq('alert.update')
    end

    it 'creates retention.update audit log when retention TTLs change' do
      expect {
        authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                            user: user,
                            params: { tool_events_retention: '180_days' }
      }.to change(OrganizationAuditLog, :count).by(1)

      expect(OrganizationAuditLog.last.action).to eq('retention.update')
    end

    it 'allows clearing alert thresholds to nil' do
      organization.retention_policy.update!(cost_threshold_cents: 500)

      authenticated_patch "/api/v1/organizations/#{organization.id}/retention_policy",
                          user: user,
                          params: { cost_threshold_cents: nil }

      expect_success
      expect(json_data[:costThresholdCents]).to be_nil
    end
  end

  describe 'GET /api/v1/organizations/:id/retention_preview' do
    it 'returns cutoff_date and estimated_records for org owner' do
      authenticated_get "/api/v1/organizations/#{organization.id}/retention_preview", user: user

      expect_success
      expect(json_data).to have_key(:cutoffDate)
      expect(json_data).to have_key(:estimatedRecords)
    end

    it 'returns cutoff_date as ISO 8601 date string when retention is not forever' do
      organization.retention_policy.update!(tool_events_retention: '90_days')

      authenticated_get "/api/v1/organizations/#{organization.id}/retention_preview", user: user

      expect_success
      expect(json_data[:cutoffDate]).to match(/\A\d{4}-\d{2}-\d{2}\z/)
    end

    it 'returns null cutoff_date when retention policy is forever' do
      organization.retention_policy.update!(
        tool_events_retention: '30_days',
        daily_aggregate_retention: 'forever'
      )
      # Stub RetentionService to simulate "forever" for tool_events_retention
      allow(RetentionService).to receive(:retention_cutoff).and_return(nil)

      authenticated_get "/api/v1/organizations/#{organization.id}/retention_preview", user: user

      expect_success
      expect(json_data[:cutoffDate]).to be_nil
      expect(json_data[:estimatedRecords]).to be_nil
    end

    it 'returns 403 for org member (non-owner)' do
      member = create(:user)
      create(:organization_membership, user: member, organization: organization, role: 'member')

      authenticated_get "/api/v1/organizations/#{organization.id}/retention_preview", user: member

      expect_forbidden
    end

    it 'returns 404 for users not in the organization (organization not visible via authorized_scope)' do
      outsider = create(:user)

      authenticated_get "/api/v1/organizations/#{organization.id}/retention_preview", user: outsider

      expect_not_found
    end

    it 'returns estimated_records as nil when COUNT query times out' do
      allow(Timeout).to receive(:timeout).and_raise(Timeout::Error)

      authenticated_get "/api/v1/organizations/#{organization.id}/retention_preview", user: user

      expect_success
      expect(json_data[:estimatedRecords]).to be_nil
    end
  end

  describe 'organization timezone' do
    let(:owner) { user }
    let(:member) { create(:user) }
    let!(:member_membership) do
      create(:organization_membership, user: member, organization: organization, role: 'member')
    end

    it 'serializes timezone UTC when unset' do
      authenticated_get "/api/v1/organizations/#{organization.id}", user: owner, organization: organization
      expect_success
      expect(json_data[:timezone]).to eq('UTC')
    end

    it 'serializes a stored IANA timezone' do
      OrganizationSetting.set(organization, 'timezone', 'America/New_York')
      authenticated_get "/api/v1/organizations/#{organization.id}", user: member, organization: organization
      expect_success
      expect(json_data[:timezone]).to eq('America/New_York')
    end

    it 'rejects a non-IANA timezone setting' do
      authenticated_put "/api/v1/organizations/#{organization.id}/settings/timezone",
                        user: owner, organization: organization, params: { value: 'Not/AZone' }
      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response[:error]).to eq('Invalid timezone')
    end

    describe 'PUT /api/v1/organizations/:id/settings/timezone' do
      it 'lets an owner store a valid IANA timezone and GET returns it' do
        authenticated_put "/api/v1/organizations/#{organization.id}/settings/timezone",
                          user: owner, organization: organization, params: { value: 'America/New_York' }
        expect_success
        expect(OrganizationSetting.find_by(organization: organization, key: 'timezone').value).to eq('America/New_York')

        authenticated_get "/api/v1/organizations/#{organization.id}", user: member, organization: organization
        expect_success
        expect(json_data[:timezone]).to eq('America/New_York')
      end

      it 'lets a global admin store a timezone' do
        create(:organization_membership, user: admin_user, organization: organization, role: 'member')

        authenticated_put "/api/v1/organizations/#{organization.id}/settings/timezone",
                          user: admin_user, organization: organization, params: { value: 'Europe/Berlin' }
        expect_success
        expect(OrganizationSetting.find_by(organization: organization, key: 'timezone').value).to eq('Europe/Berlin')
      end

      it 'forbids a plain member and leaves the value unchanged' do
        OrganizationSetting.set(organization, 'timezone', 'Europe/London')

        authenticated_put "/api/v1/organizations/#{organization.id}/settings/timezone",
                          user: member, organization: organization, params: { value: 'America/New_York' }

        expect_forbidden
        expect(OrganizationSetting.find_by(organization: organization, key: 'timezone').value).to eq('Europe/London')
      end

      it 'does not change the stored value when the timezone is invalid' do
        OrganizationSetting.set(organization, 'timezone', 'Europe/London')

        authenticated_put "/api/v1/organizations/#{organization.id}/settings/timezone",
                          user: owner, organization: organization, params: { value: 'Not/AZone' }

        expect(response).to have_http_status(:unprocessable_content)
        expect(OrganizationSetting.find_by(organization: organization, key: 'timezone').value).to eq('Europe/London')
      end
    end
  end
end
