# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Projects', type: :request do
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:organization_membership, user: user, organization: organization, role: 'owner') }

  describe 'GET /api/v1/projects' do
    let!(:personal_project) { create(:project, owner: user, organization: nil) }
    let!(:org_project) { create(:project, organization: organization, owner: nil) }
    let!(:other_project) { create(:project, owner: other_user, organization: nil) }

    it 'returns all projects the user can access' do
      authenticated_get '/api/v1/projects', user: user

      expect_success
      ids = json_data.map { |p| p[:id] }
      expect(ids).to include(personal_project.id)
      expect(ids).to include(org_project.id)
      expect(ids).not_to include(other_project.id)
    end

    it 'filters personal projects' do
      authenticated_get '/api/v1/projects', user: user, params: { personal: 'true' }

      expect_success
      ids = json_data.map { |p| p[:id] }
      expect(ids).to include(personal_project.id)
      expect(ids).not_to include(org_project.id)
    end

    it 'omits projects under inactive organizations while keeping personal projects' do
      inactive_org = create(:organization, :inactive)
      create(:organization_membership, user: user, organization: inactive_org, role: 'owner')
      inactive_project = create(:project, organization: inactive_org, owner: nil)

      authenticated_get '/api/v1/projects', user: user

      expect_success
      ids = json_data.map { |p| p[:id] }
      expect(ids).to include(personal_project.id)
      expect(ids).to include(org_project.id)
      expect(ids).not_to include(inactive_project.id)
    end
  end

  describe 'GET /api/v1/projects spanning multiple organizations' do
    let(:second_organization) { create(:organization) }
    let!(:second_membership) do
      create(:organization_membership, user: user, organization: second_organization, role: 'owner')
    end
    let!(:org_project) { create(:project, organization: organization, owner: nil) }
    let!(:second_org_project) { create(:project, organization: second_organization, owner: nil) }

    def create_event(org, project, owner_user, cost)
      create(:tool_event, organization: org, project: project, user: owner_user, cost_usd: cost)
    end

    it 'returns 200 with org and personal projects and correct per-project stats' do
      personal = create(:project, owner: user, organization: nil)
      create_event(organization, org_project, user, 1.0)
      create_event(second_organization, second_org_project, user, 2.0)
      create_event(second_organization, second_org_project, user, 3.0)
      create(:tool_event, organization: create(:organization), project: personal, user: user, cost_usd: 4.0)

      authenticated_get '/api/v1/projects', user: user

      expect_success
      by_id = json_data.index_by { |p| p[:id] }
      expect(by_id.keys).to include(org_project.id, second_org_project.id, personal.id)
      expect(by_id[org_project.id][:eventCount]).to eq(1)
      expect(by_id[second_org_project.id][:eventCount]).to eq(2)
      expect(by_id[second_org_project.id][:totalCostUsd]).to eq(5.0)
      expect(by_id[personal.id][:eventCount]).to eq(1)
    end

    it 'returns 200 when the list has several orgs and no personal projects' do
      create_event(second_organization, second_org_project, user, 2.0)

      authenticated_get '/api/v1/projects', user: user

      expect_success
      by_id = json_data.index_by { |p| p[:id] }
      expect(by_id.keys).to include(org_project.id, second_org_project.id)
      expect(by_id[second_org_project.id][:eventCount]).to eq(1)
    end

    it "counts only the requesting member's own events in every org" do
      member = create(:user)
      [ organization, second_organization ].each do |org|
        create(:organization_membership, user: member, organization: org, role: 'member')
      end
      create(:project_membership, user: member, project: org_project, role: 'member')
      create(:project_membership, user: member, project: second_org_project, role: 'member')
      create_event(organization, org_project, member, 1.0)
      create_event(organization, org_project, other_user, 10.0)
      create_event(second_organization, second_org_project, member, 2.0)
      create_event(second_organization, second_org_project, other_user, 20.0)

      authenticated_get '/api/v1/projects', user: member

      expect_success
      by_id = json_data.index_by { |p| p[:id] }
      expect(by_id.keys).to include(org_project.id, second_org_project.id)
      expect(by_id[org_project.id][:totalCostUsd]).to eq(1.0)
      expect(by_id[second_org_project.id][:totalCostUsd]).to eq(2.0)
    end

    it 'excludes projects of an inactive organization without error' do
      inactive_org = create(:organization, :inactive)
      create(:organization_membership, user: user, organization: inactive_org, role: 'owner')
      inactive_project = create(:project, organization: inactive_org, owner: nil)

      authenticated_get '/api/v1/projects', user: user

      expect_success
      ids = json_data.map { |p| p[:id] }
      expect(ids).to include(org_project.id, second_org_project.id)
      expect(ids).not_to include(inactive_project.id)
    end

    it 'returns 200 for every page when pages hold projects of different orgs' do
      seen = []
      [ 1, 2 ].each do |page|
        authenticated_get '/api/v1/projects', user: user, params: { page: page, per_page: 1 }
        expect_success
        expect(json_data.size).to eq(1)
        seen.concat(json_data.map { |p| p[:id] })
      end

      expect(seen).to include(org_project.id, second_org_project.id)
    end

    it 'returns 200 with an empty list for a user with no projects' do
      authenticated_get '/api/v1/projects', user: create(:user)

      expect_success
      expect(json_data).to eq([])
    end
  end

  describe 'GET /api/v1/organizations/:organization_id/projects' do
    let!(:org_project) { create(:project, organization: organization, owner: nil) }

    it 'returns organization projects' do
      authenticated_get "/api/v1/organizations/#{organization.id}/projects",
                        user: user,
                        organization: organization

      expect_success
      expect(json_data.first[:id]).to eq(org_project.id)
    end

    it 'includes batched lifetime aggregate stats for each project on the page' do
      other = create(:project, organization: organization, owner: nil)
      t1 = Time.zone.parse('2026-01-10T12:00:00Z')
      t2 = Time.zone.parse('2026-01-11T15:30:00Z')
      create(:tool_event, organization: organization, project: org_project, occurred_at: t1, cost_usd: 0.5)
      create(:tool_event, organization: organization, project: org_project, occurred_at: t2, cost_usd: 1.25)
      create(:tool_event, organization: organization, project: other, occurred_at: t1, cost_usd: 3.0)

      authenticated_get "/api/v1/organizations/#{organization.id}/projects",
                        user: user,
                        organization: organization

      expect_success
      by_id = json_data.index_by { |p| p[:id] }
      expect(by_id[org_project.id][:eventCount]).to eq(2)
      expect(by_id[org_project.id][:totalCostUsd]).to eq(1.75)
      expect(by_id[org_project.id][:lastEventAt]).to eq(t2.iso8601)
      expect(by_id[other.id][:eventCount]).to eq(1)
      expect(by_id[other.id][:totalCostUsd]).to eq(3.0)
      expect(by_id[other.id][:lastEventAt]).to eq(t1.iso8601)
    end

    it 'returns zero aggregates when a project has no attributed tool events' do
      authenticated_get "/api/v1/organizations/#{organization.id}/projects",
                        user: user,
                        organization: organization

      expect_success
      row = json_data.find { |p| p[:id] == org_project.id }
      expect(row[:eventCount]).to eq(0)
      expect(row[:totalCostUsd]).to eq(0.0)
      expect(row[:lastEventAt]).to be_nil
    end
  end

  describe 'GET /api/v1/projects/:id' do
    let!(:project) { create(:project, organization: organization, owner: nil) }

    it 'returns the project' do
      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect_success
      expect(json_data[:id]).to eq(project.id)
    end

    it 'includes lifetime aggregate stats from attributed tool_events' do
      t1 = Time.zone.parse('2026-02-01T08:00:00Z')
      t2 = Time.zone.parse('2026-02-02T09:00:00Z')
      create(:tool_event, organization: organization, project: project, occurred_at: t1, cost_usd: 0.1)
      create(:tool_event, organization: organization, project: project, occurred_at: t2, cost_usd: 0.2)

      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect_success
      expect(json_data[:eventCount]).to eq(2)
      expect(json_data[:totalCostUsd]).to eq(0.3)
      expect(json_data[:lastEventAt]).to eq(t2.iso8601)
    end

    it 'returns zero event count and null lastEventAt when there are no attributed events' do
      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect_success
      expect(json_data[:eventCount]).to eq(0)
      expect(json_data[:totalCostUsd]).to eq(0.0)
      expect(json_data[:lastEventAt]).to be_nil
    end

    it 'scopes lifetime aggregates to this project only' do
      other = create(:project, organization: organization, owner: nil)
      t_here = Time.zone.parse('2026-02-02T09:00:00Z')
      t_elsewhere = Time.zone.parse('2026-02-05T12:00:00Z')
      create(:tool_event, organization: organization, project: project, occurred_at: t_here, cost_usd: 0.1)
      create(:tool_event, organization: organization, project: other, occurred_at: t_elsewhere, cost_usd: 9.0)

      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect_success
      expect(json_data[:eventCount]).to eq(1)
      expect(json_data[:totalCostUsd]).to eq(0.1)
      expect(json_data[:lastEventAt]).to eq(t_here.iso8601)
    end

    context 'aggregate stats scoping for non-owner members (AIX-853)' do
      let(:member_user) { create(:user) }
      let(:other_user)  { create(:user) }

      before do
        create(:organization_membership, user: member_user, organization: organization)
        create(:project_membership,      user: member_user, project: project, role: 'member')
        # member_user's events
        create(:tool_event, project: project, organization: organization,
               user: member_user, cost_usd: 0.10, occurred_at: 1.day.ago)
        create(:tool_event, project: project, organization: organization,
               user: member_user, cost_usd: 0.05, occurred_at: 2.days.ago)
        # another user's events — must NOT appear in member's aggregate totals
        create(:tool_event, project: project, organization: organization,
               user: other_user, cost_usd: 99.0, occurred_at: 1.day.ago)
      end

      it 'returns only the member\'s own event_count and total_cost_usd' do
        authenticated_get "/api/v1/projects/#{project.id}", user: member_user

        expect_success
        expect(json_data[:eventCount]).to eq(2)
        expect(json_data[:totalCostUsd]).to be_within(0.001).of(0.15)
      end

      it 'org owner still sees full aggregate (all users)' do
        authenticated_get "/api/v1/projects/#{project.id}", user: user

        expect_success
        expect(json_data[:eventCount]).to eq(3)
        expect(json_data[:totalCostUsd]).to be_within(0.001).of(99.15)
      end
    end

    it 'includes source control summary for linked gitlab repositories' do
      connector = create(:organization_connector, organization: organization, connector_type: 'gitlab')
      repository = create(:repository, organization_connector: connector, project: project)
      create(:tool_event, organization: organization, project: project, repository: repository, tool_name: 'gitlab', event_type: 'commit')
      create(:tool_event, organization: organization, project: project, repository: repository, tool_name: 'gitlab', event_type: 'review')
      create(:tool_event, organization: organization, project: project, repository: repository, tool_name: 'gitlab', event_type: 'other', metadata: { pipeline_id: '123' })

      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect_success
      summary = json_data[:sourceControlSummary].find { |item| item[:provider] == 'gitlab' }
      expect(summary[:repositoryCount]).to eq(1)
      expect(summary[:linkedRepositoryCount]).to eq(0)
      expect(summary[:commitCount]).to eq(1)
      expect(summary[:reviewCount]).to eq(1)
      expect(summary[:pipelineCount]).to eq(1)
      expect(summary).not_to have_key(:repository_count)
      expect(summary).not_to have_key(:commit_count)
      expect(summary).not_to have_key(:review_count)
      expect(summary).not_to have_key(:pipeline_count)
    end

    it 'reports secondary links as linkedRepositoryCount without counting them as repositories' do
      connector = create(:organization_connector, organization: organization, connector_type: 'gitlab')
      other = create(:project, organization: organization, owner: nil)
      linked = create(:repository, organization_connector: connector, project: other)
      create(:tool_event, organization: organization, project: other, repository: linked, tool_name: 'gitlab', event_type: 'commit')
      create(:project_repository, project: project, repository: linked, is_primary: false)

      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect_success
      summary = json_data[:sourceControlSummary].find { |item| item[:provider] == 'gitlab' }
      expect(summary[:repositoryCount]).to eq(0)
      expect(summary[:linkedRepositoryCount]).to eq(1)
      expect(summary[:commitCount]).to eq(0)
      expect(summary[:reviewCount]).to eq(0)
      expect(summary[:pipelineCount]).to eq(0)
    end

    it 'includes linear issue throughput summary for project members' do
      connector = create(:organization_connector, :linear, organization: organization, last_sync_at: Time.zone.parse('2026-04-29T11:22:58Z'))
      project.project_settings.create!(key: 'linear_connector_id', value: connector.id.to_s)

      # One completed issue that has been updated (stateChangeCount = 1)
      create(
        :issue, :done,
        organization: organization,
        project: project,
        organization_connector: connector,
        external_id: 'issue-1',
        key: 'ENG-101',
        external_created_at: Time.zone.parse('2026-04-28T10:00:00Z'),
        external_updated_at: Time.zone.parse('2026-04-29T11:00:00Z'),
        metadata: { 'cycle_id' => 'cycle-1', 'provider' => 'linear' }
      )

      authenticated_get "/api/v1/projects/#{project.id}", user: user

      expect_success
      summary = json_data[:issueThroughputSummary].find { |item| item[:provider] == 'linear' }
      expect(summary[:issueCount]).to eq(1)
      expect(summary[:completedCount]).to eq(1)
      expect(summary[:stateChangeCount]).to eq(1)
      expect(summary[:cycleCount]).to eq(1)
      expect(summary).not_to have_key(:issue_count)
      expect(summary).not_to have_key(:completed_count)
      expect(summary).not_to have_key(:state_change_count)
      expect(summary).not_to have_key(:cycle_count)
    end

    context 'when the user left the org but has an orphaned project membership (AIX-611)' do
      let(:former_member) { create(:user) }

      before do
        org_membership = create(:organization_membership, user: former_member, organization: organization, role: 'member')
        create(:project_membership, user: former_member, project: project, role: 'member')
        # Simulate a bypass removal path (admin panel/console) that deletes the org
        # membership without cascading the project membership row.
        org_membership.delete
      end

      it 'returns 404 (project no longer visible via authorized_scope)' do
        authenticated_get "/api/v1/projects/#{project.id}", user: former_member

        expect_not_found
      end

      it 'returns 404 for the nested members resource too' do
        authenticated_get "/api/v1/projects/#{project.id}/members", user: former_member

        expect_not_found
      end

      [
        [ 'repositories', '/repositories' ],
        [ 'connectors', '/connectors' ],
        [ 'issues', '/issues' ],
        [ 'audit logs', '/audit_logs' ]
      ].each do |label, path_suffix|
        it "returns 404 for nested #{label}" do
          authenticated_get "/api/v1/projects/#{project.id}#{path_suffix}", user: former_member

          expect_not_found
        end
      end
    end

    context 'when a global admin left the org (AIX-611)' do
      let(:former_global_admin) { create(:user, :global_admin) }

      before do
        org_membership = create(:organization_membership, user: former_global_admin, organization: organization, role: 'member')
        create(:project_membership, user: former_global_admin, project: project, role: 'member')
        org_membership.destroy!
      end

      it 'returns 404 — global_admin does not bypass tenant leave' do
        authenticated_get "/api/v1/projects/#{project.id}", user: former_global_admin

        expect_not_found
      end
    end
  end

  describe 'POST /api/v1/projects' do
    it 'creates a personal project' do
      authenticated_post '/api/v1/projects', user: user, params: { name: 'My Project' }

      expect_created
      expect(json_data[:name]).to eq('My Project')
      expect(json_data[:isPersonal]).to be true
      expect(json_data[:ownerId]).to eq(user.id)
    end

    it 'creates a project.create audit log' do
      expect {
        authenticated_post '/api/v1/projects', user: user, params: { name: 'My Project' }
      }.to change(ProjectAuditLog, :count).by(1)

      expect(OrganizationAuditLog.count).to eq(0)

      log = ProjectAuditLog.last
      expect(log.action).to eq('project.create')
      expect(log.actor).to eq(user)
      expect(log.tracked_changes).to include('name' => 'My Project', 'is_personal' => true)
    end

    context 'with a git_remote_url' do
      it 'auto-provisions a primary local repository with a derived name and full_name' do
        expect {
          authenticated_post '/api/v1/projects', user: user,
                             params: { name: 'My Project', git_remote_url: 'git@github.com:acme/widget.git' }
        }.to change(Repository, :count).by(1)

        expect_created
        project = Project.find(json_data[:id])
        repo = project.repositories.sole
        expect(repo.full_name).to eq('acme/widget')
        expect(repo.name).to eq('widget')
        expect(repo.git_remote_url).to eq('https://github.com/acme/widget')
        expect(repo.provider).to eq('local')
        expect(project.project_repositories.primary.sole.repository_id).to eq(repo.id)
      end

      it 'makes the repository resolvable by RemoteResolver (what /projects/lookup uses)' do
        authenticated_post '/api/v1/projects', user: user,
                           params: { name: 'My Project', git_remote_url: 'git@github.com:acme/widget.git' }
        expect_created
        project = Project.find(json_data[:id])
        repo = project.repositories.sole

        resolved = Repositories::RemoteResolver.new(
          organization_id: nil, user_id: user.id
        ).call('git@github.com:acme/widget.git')

        expect(resolved).to eq(repo)
        expect(resolved.project_id).to eq(project.id)
      end

      it 'does not create a duplicate repository when the remote is already tracked in scope' do
        create(:repository, owner: user, organization: nil,
                            git_remote_url: 'https://github.com/acme/widget',
                            name: 'widget', full_name: 'acme/widget')

        expect {
          authenticated_post '/api/v1/projects', user: user,
                             params: { name: 'Another Project', git_remote_url: 'git@github.com:acme/widget.git' }
        }.not_to change(Repository, :count)

        expect_created
      end
    end

    it 'does not create a repository when no git_remote_url is given' do
      expect {
        authenticated_post '/api/v1/projects', user: user, params: { name: 'No Remote' }
      }.not_to change(Repository, :count)

      expect_created
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/projects' do
    it 'creates an organization project' do
      authenticated_post "/api/v1/organizations/#{organization.id}/projects",
                         user: user,
                         organization: organization,
                         params: { name: 'Org Project' }

      expect_created
      expect(json_data[:name]).to eq('Org Project')
      expect(json_data[:isPersonal]).to be false
      expect(json_data[:organizationId]).to eq(organization.id)
    end

    it 'creates project.create audit logs on the project and organization' do
      expect {
        authenticated_post "/api/v1/organizations/#{organization.id}/projects",
                           user: user,
                           organization: organization,
                           params: { name: 'Org Project' }
      }.to change(ProjectAuditLog, :count).by(1)
         .and change(OrganizationAuditLog, :count).by(1)

      expect_created
      project = Project.find(json_data[:id])
      project_log = ProjectAuditLog.find_by!(project: project, action: 'project.create')
      org_log = OrganizationAuditLog.find_by!(organization: organization, action: 'project.create')

      expect(project_log.actor).to eq(user)
      expect(project_log.tracked_changes).to include('name' => 'Org Project')
      expect(org_log.actor).to eq(user)
      expect(org_log.resource_type).to eq('Project')
      expect(org_log.resource_id).to eq(project.id)
      expect(org_log.tracked_changes).to include('name' => 'Org Project')
      expect(org_log.tracked_changes).not_to have_key('is_personal')
    end
  end

  describe 'organization-scoped project routes without X-Organization-ID (AIX-700)' do
    let!(:org_project) { create(:project, organization: organization, owner: nil) }
    let!(:other_org_project) { create(:project, organization: create(:organization), owner: nil) }
    let(:member_user) { create(:user) }
    let(:outsider_org) { create(:organization) }

    it 'lists the org projects for ?organization_id= from the query param' do
      authenticated_get '/api/v1/projects', user: user, params: { organization_id: organization.id }

      expect_success
      expect(json_data.map { |p| p[:id] }).to eq([ org_project.id ])
    end

    it 'lists the org projects for the nested route' do
      authenticated_get "/api/v1/organizations/#{organization.id}/projects", user: user

      expect_success
      expect(json_data.map { |p| p[:id] }).to eq([ org_project.id ])
    end

    it 'creates the project in the route organization' do
      authenticated_post "/api/v1/organizations/#{organization.id}/projects",
                         user: user, params: { name: 'Headerless Project' }

      expect_created
      expect(Project.find(json_data[:id]).organization).to eq(organization)
    end

    it 'returns 403 JSON for an organization the user does not belong to' do
      authenticated_get "/api/v1/organizations/#{outsider_org.id}/projects", user: user

      expect(response).to have_http_status(:forbidden)
      expect(json_response[:error]).to eq('Organization not found or access denied')
    end

    it 'returns 403 JSON for an unknown organization id' do
      authenticated_get '/api/v1/projects', user: user, params: { organization_id: SecureRandom.uuid }

      expect(response).to have_http_status(:forbidden)
      expect(json_response[:error]).to eq('Organization not found or access denied')
    end

    it 'returns 403 JSON for an inactive organization' do
      inactive_org = create(:organization, :inactive)
      create(:organization_membership, user: user, organization: inactive_org, role: 'owner')

      authenticated_get "/api/v1/organizations/#{inactive_org.id}/projects", user: user

      expect(response).to have_http_status(:forbidden)
      expect(json_response[:error]).to eq('Organization inactive or access denied')
    end

    it 'returns 400 JSON when the header organization differs from the route organization' do
      authenticated_get "/api/v1/organizations/#{outsider_org.id}/projects",
                        user: user, organization: organization

      expect(response).to have_http_status(:bad_request)
      expect(json_response[:error]).to eq('Organization mismatch')
    end

    it 'returns the policy 403 (not a 500) when a plain member creates a project without the header' do
      create(:organization_membership, user: member_user, organization: organization, role: 'member')

      authenticated_post "/api/v1/organizations/#{organization.id}/projects",
                         user: member_user, params: { name: 'Nope' }

      expect(response).to have_http_status(:forbidden)
    end

    it 'treats a blank organization_id as absent (unscoped listing)' do
      authenticated_get '/api/v1/projects', user: user, params: { organization_id: '' }

      expect_success
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/projects (duplicate name)' do
    it 'returns 422 with a name error, not a git_remote_url error, when name is duplicate and git_remote_url is blank' do
      create(:project, organization: organization, owner: nil, name: 'Duplicate Attempt', slug: nil)

      authenticated_post "/api/v1/organizations/#{organization.id}/projects",
                         user: user,
                         organization: organization,
                         params: { name: 'Duplicate Attempt' }

      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response[:errors][:name]).to be_present
      expect(json_response[:errors]).not_to have_key(:git_remote_url)
    end
  end

  describe 'POST /api/v1/organizations/:organization_id/projects (duplicate git_remote_url)' do
    it 'returns 422 with git_remote_url error naming the conflicting project when URL is duplicate' do
      existing = create(:project, organization: organization, owner: nil,
                                  git_remote_url: 'git@github.com:org/repo.git')

      authenticated_post "/api/v1/organizations/#{organization.id}/projects",
                         user: user,
                         organization: organization,
                         params: { name: 'Duplicate Attempt', git_remote_url: 'git@github.com:org/repo.git' }

      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response[:errors][:git_remote_url].first).to include(existing.name)
    end
  end

  describe 'PATCH /api/v1/projects/:id' do
    let!(:project) { create(:project, owner: user, organization: nil) }

    it 'updates the project' do
      authenticated_patch "/api/v1/projects/#{project.id}", user: user, params: { name: 'Updated' }

      expect_success
      expect(json_data[:name]).to eq('Updated')
    end

    it 'returns 404 for non-owners of personal projects (project not visible via authorized_scope)' do
      authenticated_patch "/api/v1/projects/#{project.id}", user: other_user, params: { name: 'Hacked' }

      expect_not_found
    end
  end

  describe 'DELETE /api/v1/projects/:id' do
    let!(:project) { create(:project, owner: user, organization: nil) }

    it 'deletes the project' do
      authenticated_delete "/api/v1/projects/#{project.id}", user: user

      expect_no_content
      expect(Project.find_by(id: project.id)).to be_nil
    end

    it 'does not create an organization audit log for personal projects' do
      expect {
        authenticated_delete "/api/v1/projects/#{project.id}", user: user
      }.not_to change(OrganizationAuditLog, :count)
    end

    it 'returns 422 instead of 500 when the project has dependent tool events' do
      create(:tool_event, :with_project, project: project, organization: organization)

      authenticated_delete "/api/v1/projects/#{project.id}", user: user

      expect(response).to have_http_status(:unprocessable_content)
      expect(Project.find_by(id: project.id)).to be_present
    end
  end

  describe 'DELETE /api/v1/projects/:id (organization project)' do
    let!(:org_project) { create(:project, organization: organization, owner: nil) }

    it 'creates a project.delete organization audit log before destroy' do
      project_id = org_project.id

      expect {
        authenticated_delete "/api/v1/projects/#{org_project.id}",
                           user: user,
                           organization: organization
      }.to change(OrganizationAuditLog, :count).by(1)

      expect_no_content
      expect(Project.find_by(id: project_id)).to be_nil

      log = OrganizationAuditLog.order(:created_at).last
      expect(log.action).to eq('project.delete')
      expect(log.organization).to eq(organization)
      expect(log.actor).to eq(user)
      expect(log.resource_type).to eq('Project')
      expect(log.resource_id).to eq(project_id)
      expect(log.tracked_changes).to include(
        'project_id' => project_id,
        'name' => org_project.name,
        'slug' => org_project.slug
      )
    end

    it 'rolls back the audit log if destroy! raises' do
      allow_any_instance_of(Project).to receive(:destroy!).and_raise(ActiveRecord::RecordNotDestroyed)

      initial_count = OrganizationAuditLog.count
      begin
        authenticated_delete "/api/v1/projects/#{org_project.id}",
                             user: user,
                             organization: organization
      rescue ActiveRecord::RecordNotDestroyed
        nil
      end

      expect(OrganizationAuditLog.count).to eq(initial_count)
    end
  end

  describe 'GET /api/v1/projects/:id/settings' do
    let!(:project) { create(:project, owner: user, organization: nil) }
    let!(:setting) { create(:project_setting, project: project, key: 'feature_flag', value: 'enabled') }

    it 'returns project settings' do
      authenticated_get "/api/v1/projects/#{project.id}/settings", user: user

      expect_success
      expect(json_data.first[:key]).to eq('feature_flag')
    end
  end

  describe 'PUT /api/v1/projects/:id/settings/:key' do
    let!(:project) { create(:project, owner: user, organization: nil) }

    it 'creates a settings.create audit log for a new key' do
      expect {
        authenticated_put "/api/v1/projects/#{project.id}/settings/new_key",
                          user: user,
                          params: { value: 'some_value' }
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('settings.create')
      expect(log.actor).to eq(user)
      expect(log.tracked_changes['key']).to eq('new_key')
      expect(log.tracked_changes['after']).to eq('some_value')
    end

    it 'creates a settings.update audit log for an existing key' do
      create(:project_setting, project: project, key: 'existing_key', value: 'old_value')

      expect {
        authenticated_put "/api/v1/projects/#{project.id}/settings/existing_key",
                          user: user,
                          params: { value: 'new_value' }
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('settings.update')
      expect(log.actor).to eq(user)
      expect(log.tracked_changes['key']).to eq('existing_key')
      expect(log.tracked_changes['before']).to eq('old_value')
      expect(log.tracked_changes['after']).to eq('new_value')
    end
  end

  describe 'DELETE /api/v1/projects/:id/settings/:key' do
    let!(:project) { create(:project, owner: user, organization: nil) }
    let!(:setting) { create(:project_setting, project: project, key: 'delete_me', value: 'goodbye') }

    it 'creates a settings.delete audit log' do
      expect {
        authenticated_delete "/api/v1/projects/#{project.id}/settings/delete_me", user: user
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('settings.delete')
      expect(log.actor).to eq(user)
      expect(log.tracked_changes['key']).to eq('delete_me')
      expect(log.tracked_changes['before']).to eq('goodbye')
    end
  end

  describe 'GET /api/v1/projects/:id/stats' do
    let!(:project) { create(:project, organization: organization, owner: nil) }

    context 'with events' do
      before do
        # Create tool events for this project
        create(:tool_event, project: project, organization: organization, occurred_at: 1.day.ago, cost_usd: 0.10)
        create(:tool_event, project: project, organization: organization, occurred_at: 2.days.ago, cost_usd: 0.20)
        create(:tool_event, project: project, organization: organization, occurred_at: 3.days.ago, cost_usd: 0.15)
      end

      it 'returns daily event statistics' do
        authenticated_get "/api/v1/projects/#{project.id}/stats", user: user

        expect_success
        expect(json_response[:daily]).to be_an(Array)
        expect(json_response[:totalEvents]).to eq(3)
        expect(json_response[:totalCost]).to be_within(0.01).of(0.45)
      end

      it 'respects the days parameter' do
        authenticated_get "/api/v1/projects/#{project.id}/stats", user: user, params: { days: 1 }

        expect_success
        expect(json_response[:totalEvents]).to eq(1)
      end
    end

    context 'without events' do
      it 'returns empty stats' do
        authenticated_get "/api/v1/projects/#{project.id}/stats", user: user

        expect_success
        expect(json_response[:daily]).to eq([])
        expect(json_response[:totalEvents]).to eq(0)
        expect(json_response[:totalCost]).to eq(0.0)
      end
    end

    it 'returns 404 for unauthorized users (project not visible via authorized_scope)' do
      authenticated_get "/api/v1/projects/#{project.id}/stats", user: other_user

      expect_not_found
    end

    context 'with a project member (non-owner) and mixed-user events' do
      let(:member_user) { create(:user) }
      let(:other_project_user) { create(:user) }
      let!(:member_org_membership) { create(:organization_membership, user: member_user, organization: organization) }
      let!(:member_project_membership) { create(:project_membership, user: member_user, project: project, role: 'member') }

      before do
        create(:tool_event, project: project, organization: organization,
               user: member_user, occurred_at: 1.day.ago, cost_usd: 0.05, tokens_in: 100, tokens_out: 50)
        create(:tool_event, project: project, organization: organization,
               user: member_user, occurred_at: 2.days.ago, cost_usd: 0.03, tokens_in: 80, tokens_out: 40)
        # another user's events — must NOT appear in member's stats
        create(:tool_event, project: project, organization: organization,
               user: other_project_user, occurred_at: 1.day.ago, cost_usd: 0.99, tokens_in: 1000, tokens_out: 500)
      end

      it 'returns only the member\'s own stats' do
        authenticated_get "/api/v1/projects/#{project.id}/stats", user: member_user

        expect_success
        expect(json_response[:totalEvents]).to eq(2)
        expect(json_response[:totalCost]).to be_within(0.001).of(0.08)
        expect(json_response[:totalTokensIn]).to eq(180)
        expect(json_response[:totalTokensOut]).to eq(90)
      end

      it 'scopes previousPeriod to the member\'s own events' do
        # Event in previous period for other_project_user only — must not appear
        create(:tool_event, project: project, organization: organization,
               user: other_project_user, occurred_at: 35.days.ago, cost_usd: 5.00)

        authenticated_get "/api/v1/projects/#{project.id}/stats", user: member_user

        expect_success
        expect(json_response[:previousPeriod][:totalEvents]).to eq(0)
        expect(json_response[:previousPeriod][:totalCost]).to eq(0.0)
      end

      it 'project owner still sees all-user aggregate stats' do
        authenticated_get "/api/v1/projects/#{project.id}/stats", user: user

        expect_success
        # user is org owner — sees all 3 events
        expect(json_response[:totalEvents]).to eq(3)
      end
    end
  end

  describe 'GET /api/v1/projects/:id/stats/daily_by_tool' do
    let!(:project) { create(:project, organization: organization, owner: nil) }

    context 'with events from multiple tools' do
      before do
        create(:tool_event, project: project, organization: organization, tool_name: 'claude_code', occurred_at: 1.day.ago)
        create(:tool_event, project: project, organization: organization, tool_name: 'claude_code', occurred_at: 1.day.ago)
        create(:tool_event, project: project, organization: organization, tool_name: 'cursor', occurred_at: 1.day.ago)
        create(:tool_event, project: project, organization: organization, tool_name: 'github_copilot', occurred_at: 2.days.ago)
      end

      it 'returns daily data grouped by tool' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user

        expect_success
        expect(json_response[:data]).to be_an(Array)
        expect(json_response[:tools]).to include('claude_code')
      end

      it 'includes top tools and Other category' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user

        expect_success
        expect(json_response[:tools]).to include('Other')
      end
    end

    context 'without events' do
      it 'returns zero-filled data for the requested window' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 7 }

        expect_success
        expect(json_response[:data].length).to eq(8) # 7 days + today, zero-filled
        expect(json_response[:data]).to all(have_key(:date))
        expect(json_response[:tools]).to eq([ 'Other' ])
      end
    end

    context 'with granularity=day (default)' do
      before do
        create(:tool_event, project: project, organization: organization, tool_name: 'claude_code',
               occurred_at: 2.days.ago)
        create(:tool_event, project: project, organization: organization, tool_name: 'claude_code',
               occurred_at: 2.days.ago)
        create(:tool_event, project: project, organization: organization, tool_name: 'cursor',
               occurred_at: 1.day.ago)
      end

      it 'returns daily data points for the specified days window' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 7 }

        expect_success
        dates = json_response[:data].map { |d| d[:date] }
        expect(dates.length).to eq(8) # today + 7 days back
        expect(json_response[:granularity]).to eq('day')
      end

      it 'zero-fills days with no events' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 7 }

        expect_success
        today = json_response[:data].find { |d| d[:date] == Date.today.iso8601 }
        expect(today).to be_present
        expect(today.keys).to contain_exactly(:date)
      end
    end

    context 'with granularity=month' do
      before do
        create(:tool_event, project: project, organization: organization, tool_name: 'claude_code',
               occurred_at: 2.months.ago)
        create(:tool_event, project: project, organization: organization, tool_name: 'claude_code',
               occurred_at: 2.months.ago)
        create(:tool_event, project: project, organization: organization, tool_name: 'cursor',
               occurred_at: 1.month.ago)
      end

      it 'returns monthly buckets for days=365' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 365, granularity: 'month' }

        expect_success
        expect(json_response[:data].length).to eq(13) # current month + 12 months back
        expect(json_response[:granularity]).to eq('month')
      end

      it 'zero-fills months with no events' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 365, granularity: 'month' }

        expect_success
        this_month = Date.today.beginning_of_month.iso8601
        current_bucket = json_response[:data].find { |d| d[:date] == this_month }
        expect(current_bucket).to be_present
      end

      it 'aggregates tool events by month correctly' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 365, granularity: 'month' }

        expect_success
        two_months_ago = 2.months.ago.beginning_of_month.to_date.iso8601
        bucket = json_response[:data].find { |d| d[:date] == two_months_ago }
        expect(bucket).to be_present
        expect(bucket[:claude_code]).to eq(2)
      end

      it 'returns granularity=month in response' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 365, granularity: 'month' }

        expect_success
        expect(json_response[:granularity]).to eq('month')
      end
    end

    context 'with days=90' do
      before do
        create(:tool_event, project: project, organization: organization, tool_name: 'claude_code',
               occurred_at: 45.days.ago)
      end

      it 'returns 91 daily data points (zero-filled)' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user,
                          params: { days: 90 }

        expect_success
        expect(json_response[:data].length).to eq(91) # today + 90 days back
        expect(json_response[:granularity]).to eq('day')
      end
    end

    context 'with a project member (non-owner)' do
      let(:member_user) { create(:user) }
      let(:other_project_user) { create(:user) }
      let!(:member_org_membership) { create(:organization_membership, user: member_user, organization: organization) }
      let!(:member_project_membership) { create(:project_membership, user: member_user, project: project, role: 'member') }

      before do
        create(:tool_event, project: project, organization: organization,
               user: member_user, tool_name: 'claude_code', occurred_at: 1.day.ago)
        # other user's event — must not appear in member's tool list
        create(:tool_event, project: project, organization: organization,
               user: other_project_user, tool_name: 'cursor', occurred_at: 1.day.ago)
      end

      it 'returns only the member\'s own daily tool usage' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: member_user

        expect_success
        expect(json_response[:tools]).to include('claude_code')
        expect(json_response[:tools]).not_to include('cursor')
      end
    end
  end

  describe 'GET /api/v1/projects/:id/members' do
    let!(:project) { create(:project, organization: organization, owner: nil) }

    context 'with project members' do
      let!(:project_membership) { create(:project_membership, project: project, user: user, role: 'owner') }

      it 'returns project members' do
        authenticated_get "/api/v1/projects/#{project.id}/members", user: user

        expect_success
        expect(json_response[:data]).to be_an(Array)
        expect(json_response[:data].length).to eq(1)
        expect(json_response[:data].first[:userId]).to eq(user.id)
        expect(json_response[:data].first[:role]).to eq('owner')
      end

      it 'includes member details' do
        authenticated_get "/api/v1/projects/#{project.id}/members", user: user

        expect_success
        member_data = json_response[:data].first
        expect(member_data).to have_key(:email)
        expect(member_data).to have_key(:name)
        expect(member_data).to have_key(:avatarUrl)
        expect(member_data).to have_key(:joinedAt)
      end
    end

    context 'without project members' do
      it 'returns empty array' do
        authenticated_get "/api/v1/projects/#{project.id}/members", user: user

        expect_success
        expect(json_response[:data]).to eq([])
      end
    end

    it 'returns 404 for unauthorized users (project not visible via authorized_scope)' do
      authenticated_get "/api/v1/projects/#{project.id}/members", user: other_user

      expect_not_found
    end
  end

  describe 'GET /api/v1/projects/:id/retention_policy' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:project_membership) { create(:project_membership, project: project, user: user, role: "owner") }

    it 'returns the retention policy with camelCase keys' do
      authenticated_get "/api/v1/projects/#{project.id}/retention_policy", user: user

      expect_success
      expect(json_data[:rawEventTtl]).to eq('24_hours')
      expect(json_data[:toolEventsRetention]).to eq('90_days')
      expect(json_data[:hourlyAggregateRetention]).to eq('365_days')
      expect(json_data[:dailyAggregateRetention]).to eq('forever')
      expect(json_data[:projectId]).to eq(project.id)
    end

    it 'returns 404 for non-admin members (not a project member — project not visible via authorized_scope)' do
      non_admin = create(:user)
      create(:organization_membership, user: non_admin, organization: organization, role: 'member')
      authenticated_get "/api/v1/projects/#{project.id}/retention_policy", user: non_admin

      expect_not_found
    end

    it 'returns 401 for unauthenticated requests' do
      get "/api/v1/projects/#{project.id}/retention_policy"

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'GET /api/v1/projects/:id/stats/commits_by_user' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:other_member) { create(:user) }

    context 'with commit events' do
      before do
        create(:tool_event, project: project, organization: organization,
               user: user, event_type: 'commit', tool_name: 'github_copilot',
               occurred_at: 1.day.ago)
        create(:tool_event, project: project, organization: organization,
               user: user, event_type: 'commit', tool_name: 'github_copilot',
               occurred_at: 2.days.ago)
        create(:tool_event, project: project, organization: organization,
               user: other_member, event_type: 'commit', tool_name: 'github_copilot',
               occurred_at: 1.day.ago)
      end

      it 'returns pagination meta' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/commits_by_user", user: user

        expect_success
        expect(json_response[:meta]).to include(
          :current_page, :total_pages, :total_count, :per_page
        )
      end

      it 'returns commit counts grouped by user' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/commits_by_user", user: user

        expect_success
        data = json_response[:data]
        top_user = data.find { |d| d[:userId] == user.id }
        expect(top_user[:commitCount]).to eq(2)
      end

      it 'respects per_page param' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/commits_by_user",
                          user: user, params: { per_page: 1 }

        expect_success
        expect(json_response[:data].length).to eq(1)
        expect(json_response[:meta][:total_count]).to eq(2)
        expect(json_response[:meta][:total_pages]).to eq(2)
      end

      it 'respects page param' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/commits_by_user",
                          user: user, params: { per_page: 1, page: 2 }

        expect_success
        expect(json_response[:data].length).to eq(1)
        expect(json_response[:meta][:current_page]).to eq(2)
      end
    end

    context 'with a commit author who is not a project contributor (AIX-861)' do
      let(:non_contributor) { create(:user) }

      before do
        create(:organization_membership, user: non_contributor, organization: organization, role: 'member')
        create(:tool_event, project: project, organization: organization, user: user,
               event_type: 'commit', tool_name: 'github', occurred_at: 1.day.ago)
        create(:tool_event, project: project, organization: organization, user: non_contributor,
               event_type: 'commit', tool_name: 'github', occurred_at: 1.day.ago)
      end

      it 'folds the non-contributor commits into an Unattributed row, preserving the total' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/commits_by_user", user: user

        expect_success
        data = json_response[:data]
        expect(data.map { |d| d[:userId] }).not_to include(non_contributor.id)
        unattributed = data.find { |d| d[:name] == 'Unattributed' }
        expect(unattributed[:userId]).to be_nil
        expect(unattributed[:commitCount]).to eq(1)
        expect(data.sum { |d| d[:commitCount] }).to eq(2)
      end
    end

    context 'without commit events' do
      it 'returns empty data with pagination meta' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/commits_by_user", user: user

        expect_success
        expect(json_response[:data]).to eq([])
        expect(json_response[:meta][:total_count]).to eq(0)
      end
    end

    it 'returns 404 for unauthorized users (project not visible via authorized_scope)' do
      authenticated_get "/api/v1/projects/#{project.id}/stats/commits_by_user", user: other_user

      expect_not_found
    end

    describe 'per-person access by role (US 10)' do
      def join_org(person, role: 'member', org: organization)
        create(:organization_membership, user: person, organization: org, role: role)
      end

      def join_project(person, role, target: project)
        create(:project_membership, project: target, user: person, role: role)
      end

      let(:path) { "/api/v1/projects/#{project.id}/stats/commits_by_user" }
      let(:person) { create(:user) }

      it 'returns 200 to an org owner without a project_memberships row' do
        authenticated_get path, user: user

        expect_success
      end

      it 'returns 200 to a project owner' do
        join_org(person)
        join_project(person, 'owner')

        authenticated_get path, user: person

        expect_success
      end

      it 'returns 200 to a project viewer (card #68)' do
        join_org(person)
        join_project(person, 'viewer')

        authenticated_get path, user: person

        expect_success
      end

      it 'returns 403 to a project member (PM)' do
        join_org(person)
        join_project(person, 'member')

        authenticated_get path, user: person

        expect_forbidden
      end

      it 'returns 404 to an org member with no project membership' do
        join_org(person)

        authenticated_get path, user: person

        expect_not_found
      end

      it 'returns 404 to a viewer whose org membership was removed (orphaned row)' do
        org_membership = join_org(person)
        join_project(person, 'viewer')
        org_membership.delete

        authenticated_get path, user: person

        expect_not_found
      end

      it 'is per project: owner of A gets 200 on A, PM of B gets 403 on B' do
        project_b = create(:project, organization: organization, owner: nil)
        join_org(person)
        join_project(person, 'owner')
        join_project(person, 'member', target: project_b)

        authenticated_get path, user: person
        expect_success

        authenticated_get "/api/v1/projects/#{project_b.id}/stats/commits_by_user", user: person
        expect_forbidden
      end

      it 'returns 200 to the owner of a personal project' do
        personal = create(:project, owner: person, organization: nil)

        authenticated_get "/api/v1/projects/#{personal.id}/stats/commits_by_user", user: person

        expect_success
      end
    end
  end

  describe 'GET /api/v1/projects/:id/stats/by_repository' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:repo_a) { create(:repository, :local, organization: organization, project: project, name: 'backend') }
    let!(:repo_b) { create(:repository, :local, organization: organization, project: project, name: 'frontend') }

    context 'with attributed events' do
      before do
        create(:tool_event, project: project, organization: organization, repository: repo_a,
               tokens_in: 100, tokens_out: 50, cost_usd: 1.5, occurred_at: 1.day.ago)
        create(:tool_event, project: project, organization: organization, repository: repo_a,
               tokens_in: 200, tokens_out: 100, cost_usd: 2.5, occurred_at: 2.days.ago)
        create(:tool_event, project: project, organization: organization, repository: repo_b,
               tokens_in: 10, tokens_out: 5, cost_usd: 0.25, occurred_at: 1.day.ago)
        # Unattributed (no repository) event — must not appear as a repo row.
        create(:tool_event, project: project, organization: organization, repository: nil,
               tokens_in: 999, tokens_out: 999, cost_usd: 9.99, occurred_at: 1.day.ago)
      end

      it 'returns per-repository token/cost/event breakdown' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        rows = json_response[:data]
        backend = rows.find { |r| r[:repositoryId] == repo_a.id }
        expect(backend[:name]).to eq('backend')
        expect(backend[:eventCount]).to eq(2)
        expect(backend[:tokensTotal]).to eq(450)
        expect(backend[:costUsd]).to eq(4.0)
      end

      it 'orders repositories by cost descending' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        ids = json_response[:data].map { |r| r[:repositoryId] }
        expect(ids.first(2)).to eq([ repo_a.id, repo_b.id ])
      end

      it 'excludes events with no repository attribution' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        expect(json_response[:data].sum { |r| r[:eventCount] }).to eq(3)
      end

      it 'respects the days window' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository",
                          user: user, params: { days: 1 }

        expect_success
        backend = json_response[:data].find { |r| r[:repositoryId] == repo_a.id }
        expect(backend[:eventCount]).to eq(1)
      end

      it 'flags primary-owned repositories with isPrimary true' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        backend = json_response[:data].find { |r| r[:repositoryId] == repo_a.id }
        expect(backend[:isPrimary]).to be(true)
      end
    end

    context 'with a repository linked from another project (visibility only)' do
      let!(:other_project) { create(:project, organization: organization, owner: nil) }
      let!(:shared_repo) do
        create(:repository, :local, organization: organization, project: other_project, name: 'shared-lib')
      end

      before do
        # shared_repo's events are attributed to other_project (its primary).
        create(:tool_event, project: other_project, organization: organization, repository: shared_repo,
               tokens_in: 300, tokens_out: 100, cost_usd: 5.0, occurred_at: 1.day.ago)
        # Link it to `project` for visibility.
        create(:project_repository, project: project, repository: shared_repo, is_primary: false)
      end

      it 'includes the linked repository usage flagged as non-primary' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        row = json_response[:data].find { |r| r[:repositoryId] == shared_repo.id }
        expect(row).to be_present
        expect(row[:name]).to eq('shared-lib')
        expect(row[:eventCount]).to eq(1)
        expect(row[:tokensTotal]).to eq(400)
        expect(row[:isPrimary]).to be(false)
      end
    end

    context 'counting rule for secondary links' do
      let!(:primary_project) { create(:project, organization: organization, owner: nil, name: 'Core API') }
      let!(:third_project) { create(:project, organization: organization, owner: nil) }
      let!(:shared_repo) do
        create(:repository, :local, organization: organization, project: primary_project, name: 'shared-lib')
      end

      before do
        create(:tool_event, project: project, organization: organization, repository: repo_a,
               tokens_in: 100, tokens_out: 50, cost_usd: 1.5, occurred_at: 1.day.ago)
        create(:tool_event, project: primary_project, organization: organization, repository: shared_repo,
               tokens_in: 300, tokens_out: 100, cost_usd: 5.0, occurred_at: 1.day.ago)
        create(:project_repository, project: project, repository: shared_repo, is_primary: false)
        create(:project_repository, project: third_project, repository: shared_repo, is_primary: false)
      end

      it 'marks linked rows and names the current primary project' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        linked = json_response[:data].find { |r| r[:repositoryId] == shared_repo.id }
        own = json_response[:data].find { |r| r[:repositoryId] == repo_a.id }
        expect(linked[:linked]).to be(true)
        expect(linked[:primaryProject]).to eq(id: primary_project.id, name: 'Core API')
        expect(own[:linked]).to be(false)
      end

      it 'excludes linked rows from meta.totals' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        totals = json_response[:meta][:totals]
        expect(totals[:eventCount]).to eq(1)
        expect(totals[:tokensTotal]).to eq(150)
        expect(totals[:costUsd]).to eq(1.5)
      end

      it 'shows the repository as linked in every secondary project and as primary in its own' do
        authenticated_get "/api/v1/projects/#{third_project.id}/stats/by_repository", user: user
        expect(json_response[:data].find { |r| r[:repositoryId] == shared_repo.id }[:linked]).to be(true)

        authenticated_get "/api/v1/projects/#{primary_project.id}/stats/by_repository", user: user
        row = json_response[:data].find { |r| r[:repositoryId] == shared_repo.id }
        expect(row[:linked]).to be(false)
        expect(row[:isPrimary]).to be(true)
      end

      it 'keeps linked events out of the secondary project stats' do
        authenticated_get "/api/v1/projects/#{project.id}/stats", user: user, params: { days: 30 }

        expect_success
        expect(json_response[:totalEvents]).to eq(1)
        expect(json_response[:totalCost]).to be_within(0.001).of(1.5)
      end

      it 'keeps linked events out of the secondary project daily_by_tool series' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: user, params: { days: 30 }

        expect_success
        counted = json_response[:data].sum do |bucket|
          bucket.except(:date).values.grep(Integer).sum
        end
        expect(counted).to eq(1)
      end

      it 'returns nothing for the Team tab project and repository filter on a linked repository' do
        authenticated_get "/api/v1/organizations/#{organization.id}/stats/overview",
                          user: user, organization: organization,
                          params: { all_time: true, project_id: project.id, repository_id: shared_repo.id }

        expect_success
        expect(json_response[:total_events]).to eq(0)
      end

      it 'counts each event once in org totals despite two secondary links' do
        authenticated_get "/api/v1/organizations/#{organization.id}/stats/overview",
                          user: user, organization: organization, params: { all_time: true }

        expect_success
        # repo_a event (1) + shared_repo event (1); the two secondary links add nothing.
        expect(json_response[:total_events]).to eq(2)
      end

      it 'returns zero totals and no linked row when the linked repository has no events in the window' do
        ToolEvent.where(repository_id: shared_repo.id).delete_all
        ToolEvent.where(repository_id: repo_a.id).delete_all

        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect(json_response[:data]).to eq([])
        expect(json_response[:meta][:totals]).to eq(eventCount: 0, tokensTotal: 0, costUsd: 0)
      end

      it 'omits a linked repository without events while primary totals stay correct' do
        ToolEvent.where(repository_id: shared_repo.id).delete_all

        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        expect(json_response[:data].map { |r| r[:repositoryId] }).to eq([ repo_a.id ])
        expect(json_response[:meta][:totals]).to eq(eventCount: 1, tokensTotal: 150, costUsd: 1.5)
      end

      it 'returns primaryProject null for a linked repository with no primary project' do
        orphan = create(:repository, :local, organization: organization, project: nil, name: 'orphan')
        create(:tool_event, project: nil, organization: organization, repository: orphan,
               tokens_in: 1, tokens_out: 1, cost_usd: 0.1, occurred_at: 1.day.ago)
        create(:project_repository, project: project, repository: orphan, is_primary: false)

        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        row = json_response[:data].find { |r| r[:repositoryId] == orphan.id }
        expect(row[:linked]).to be(true)
        expect(row[:primaryProject]).to be_nil
      end

      it 'labels with the current primary after the primary project changes' do
        shared_repo.update!(project: third_project)

        authenticated_get "/api/v1/projects/#{primary_project.id}/stats/by_repository", user: user

        row = json_response[:data].find { |r| r[:repositoryId] == shared_repo.id }
        expect(row[:linked]).to be(true)
        expect(row[:primaryProject][:id]).to eq(third_project.id)
        # historical events keep the old project_id
        expect(ToolEvent.where(repository_id: shared_repo.id).pluck(:project_id)).to eq([ primary_project.id ])
      end
    end

    context 'without events' do
      it 'returns an empty array' do
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: user

        expect_success
        expect(json_response[:data]).to eq([])
      end
    end

    it 'returns 404 for unauthorized users' do
      authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: other_user

      expect_not_found
    end

    context 'with project roles' do
      let(:role_user) { create(:user) }

      before do
        create(:organization_membership, user: role_user, organization: organization, role: 'member')
        create(:tool_event, project: project, organization: organization, repository: repo_a,
               tokens_in: 100, tokens_out: 50, cost_usd: 1.5, occurred_at: 1.day.ago)
      end

      it 'serves a project owner' do
        create(:project_membership, user: role_user, project: project, role: 'owner')
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: role_user

        expect_success
        expect(json_response[:data].map { |r| r[:repositoryId] }).to include(repo_a.id)
      end

      it 'serves a project viewer' do
        create(:project_membership, user: role_user, project: project, role: 'viewer')
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: role_user

        expect_success
        expect(json_response[:data].map { |r| r[:repositoryId] }).to include(repo_a.id)
      end

      it 'refuses a plain project member with 403 and no data' do
        create(:project_membership, user: role_user, project: project, role: 'member')
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: role_user

        expect_forbidden
        expect(response.body).not_to include('backend')
      end

      it 'serves the project the user owns and refuses the one they are only a member of' do
        project_b = create(:project, organization: organization, owner: nil)
        create(:repository, :local, organization: organization, project: project_b, name: 'other-repo')
        create(:project_membership, user: role_user, project: project, role: 'owner')
        create(:project_membership, user: role_user, project: project_b, role: 'member')

        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: role_user
        expect_success

        authenticated_get "/api/v1/projects/#{project_b.id}/stats/by_repository", user: role_user
        expect_forbidden
      end

      it 'returns 404 for a viewer whose org membership was removed' do
        create(:project_membership, user: role_user, project: project, role: 'viewer')
        role_user.organization_memberships.find_by(organization: organization).delete
        authenticated_get "/api/v1/projects/#{project.id}/stats/by_repository", user: role_user.reload

        expect_not_found
      end
    end
  end

  describe 'PATCH /api/v1/projects/:id/retention_policy' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:project_membership) { create(:project_membership, project: project, user: user, role: "owner") }

    it 'updates the retention policy and returns 200' do
      authenticated_patch "/api/v1/projects/#{project.id}/retention_policy",
                          user: user,
                          params: { raw_event_ttl: '48_hours' }

      expect_success
      expect(json_data[:rawEventTtl]).to eq('48_hours')
    end

    it 'creates a project audit log on update' do
      expect {
        authenticated_patch "/api/v1/projects/#{project.id}/retention_policy",
                            user: user,
                            params: { tool_events_retention: '180_days' }
      }.to change(ProjectAuditLog, :count).by(1)

      log = ProjectAuditLog.last
      expect(log.action).to eq('retention.update')
      expect(log.actor).to eq(user)
    end

    it 'creates alert.update when alert thresholds change' do
      expect {
        authenticated_patch "/api/v1/projects/#{project.id}/retention_policy",
                            user: user,
                            params: { cost_threshold_cents: 500, alert_enabled: true }
      }.to change(ProjectAuditLog, :count).by(1)

      expect(ProjectAuditLog.last.action).to eq('alert.update')
    end

    it 'returns 422 with errors for invalid enum value' do
      authenticated_patch "/api/v1/projects/#{project.id}/retention_policy",
                          user: user,
                          params: { raw_event_ttl: 'invalid_value' }

      expect(response).to have_http_status(:unprocessable_content)
      expect(json_response[:errors]).to be_present
    end

    it 'returns 404 for non-admin members (not a project member — project not visible via authorized_scope)' do
      non_admin = create(:user)
      create(:organization_membership, user: non_admin, organization: organization, role: 'member')
      authenticated_patch "/api/v1/projects/#{project.id}/retention_policy",
                          user: non_admin,
                          params: { raw_event_ttl: '48_hours' }

      expect_not_found
    end

    it 'persists cost_threshold_cents and token_threshold alert fields' do
      authenticated_patch "/api/v1/projects/#{project.id}/retention_policy",
                          user: user,
                          params: { cost_threshold_cents: 200, token_threshold: 50_000, alert_enabled: true }

      expect_success
      expect(json_data[:costThresholdCents]).to eq(200)
      expect(json_data[:tokenThreshold]).to eq(50_000)
      expect(json_data[:alertEnabled]).to be true
    end
  end

  describe 'POST /api/v1/projects/:id/link_jira' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:project_membership) { create(:project_membership, project: project, user: user, role: "owner") }
    let!(:connector) { create(:organization_connector, :jira, organization: organization) }

    it 'saves jira_connector_id and jira_project_key settings' do
      authenticated_post "/api/v1/projects/#{project.id}/link_jira",
                         user: user,
                         params: { connector_id: connector.id, jira_project_key: 'SCRUM' }

      expect_success
      expect(json_data[:linked]).to be true
      expect(project.project_settings.find_by(key: 'jira_connector_id')&.value).to eq(connector.id.to_s)
      expect(project.project_settings.find_by(key: 'jira_project_key')&.value).to eq('SCRUM')
    end

    it 'overwrites existing settings on re-link' do
      project.project_settings.create!(key: 'jira_connector_id', value: connector.id.to_s)
      project.project_settings.create!(key: 'jira_project_key', value: 'OLD')

      authenticated_post "/api/v1/projects/#{project.id}/link_jira",
                         user: user,
                         params: { connector_id: connector.id, jira_project_key: 'NEW' }

      expect_success
      expect(project.reload.project_settings.find_by(key: 'jira_project_key')&.value).to eq('NEW')
    end

    it 'deletes issues from the previously linked project on re-link' do
      project.project_settings.create!(key: 'jira_connector_id', value: connector.id.to_s)
      project.project_settings.create!(key: 'jira_project_key', value: 'OLD')
      create_list(:issue, 2, project: project, organization: organization,
                             organization_connector: connector, provider_project_key: 'OLD')

      authenticated_post "/api/v1/projects/#{project.id}/link_jira",
                         user: user,
                         params: { connector_id: connector.id, jira_project_key: 'NEW' }

      expect_success
      expect(project.issues.count).to eq(0)
    end

    it 'returns 404 when connector belongs to another org' do
      other_org = create(:organization)
      other_connector = create(:organization_connector, :jira, organization: other_org)

      authenticated_post "/api/v1/projects/#{project.id}/link_jira",
                         user: user,
                         params: { connector_id: other_connector.id, jira_project_key: 'SCRUM' }

      expect_not_found
    end

    it 'returns 403 for project members without update permission' do
      member_only = create(:user)
      create(:organization_membership, user: member_only, organization: organization, role: 'member')
      create(:project_membership, project: project, user: member_only, role: 'member')

      authenticated_post "/api/v1/projects/#{project.id}/link_jira",
                         user: member_only,
                         params: { connector_id: connector.id, jira_project_key: 'SCRUM' }

      expect_forbidden
    end

    it 'returns 401 without authentication' do
      post "/api/v1/projects/#{project.id}/link_jira",
           params: { connector_id: connector.id, jira_project_key: 'SCRUM' }

      expect_unauthorized
    end

    it 'returns 422 for an invalid jira_project_key format' do
      authenticated_post "/api/v1/projects/#{project.id}/link_jira",
                         user: user,
                         params: { connector_id: connector.id, jira_project_key: 'invalid key!' }

      expect_unprocessable
    end
  end

  describe 'POST /api/v1/projects/:id/link_linear' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:project_membership) { create(:project_membership, project: project, user: user, role: "owner") }
    let!(:connector) { create(:organization_connector, :linear, organization: organization) }

    it 'saves linear connector and project settings' do
      authenticated_post "/api/v1/projects/#{project.id}/link_linear",
                         user: user,
                         params: { connector_id: connector.id, linear_project_id: 'project-1', linear_project_name: 'Platform' }

      expect_success
      expect(json_data[:linked]).to be true
      expect(project.project_settings.find_by(key: 'linear_connector_id')&.value).to eq(connector.id.to_s)
      expect(project.project_settings.find_by(key: 'linear_project_id')&.value).to eq('project-1')
      expect(project.project_settings.find_by(key: 'linear_project_name')&.value).to eq('Platform')
    end

    it 'clears jira settings when switching providers' do
      jira_connector = create(:organization_connector, :jira, organization: organization)
      project.project_settings.create!(key: 'jira_connector_id', value: jira_connector.id.to_s)
      project.project_settings.create!(key: 'jira_project_key', value: 'SCRUM')

      authenticated_post "/api/v1/projects/#{project.id}/link_linear",
                         user: user,
                         params: { connector_id: connector.id, linear_project_id: 'project-1', linear_project_name: 'Platform' }

      expect_success
      expect(project.reload.project_settings.find_by(key: 'jira_connector_id')).to be_nil
      expect(project.project_settings.find_by(key: 'jira_project_key')).to be_nil
    end

    it 'deletes issues from the previously linked provider when switching' do
      jira_connector = create(:organization_connector, :jira, organization: organization)
      project.project_settings.create!(key: 'jira_connector_id', value: jira_connector.id.to_s)
      project.project_settings.create!(key: 'jira_project_key', value: 'SCRUM')
      create_list(:issue, 2, project: project, organization: organization,
                             organization_connector: jira_connector, provider_project_key: 'SCRUM')

      authenticated_post "/api/v1/projects/#{project.id}/link_linear",
                         user: user,
                         params: { connector_id: connector.id, linear_project_id: 'project-1', linear_project_name: 'Platform' }

      expect_success
      expect(project.issues.count).to eq(0)
    end

    it 'returns 403 for project members without admin permission' do
      member_only = create(:user)
      create(:organization_membership, user: member_only, organization: organization, role: 'member')
      create(:project_membership, project: project, user: member_only, role: 'member')

      authenticated_post "/api/v1/projects/#{project.id}/link_linear",
                         user: member_only,
                         params: { connector_id: connector.id, linear_project_id: 'project-1', linear_project_name: 'Platform' }

      expect_forbidden
    end

    it 'returns 401 without authentication' do
      post "/api/v1/projects/#{project.id}/link_linear",
           params: { connector_id: connector.id, linear_project_id: 'project-1', linear_project_name: 'Platform' }

      expect_unauthorized
    end

    it 'returns 422 when connector_id belongs to a non-linear connector' do
      jira_connector = create(:organization_connector, :jira, organization: organization)

      authenticated_post "/api/v1/projects/#{project.id}/link_linear",
                         user: user,
                         params: { connector_id: jira_connector.id, linear_project_id: 'project-1', linear_project_name: 'Platform' }

      expect_unprocessable
    end
  end

  describe 'POST /api/v1/projects/:id/sync_issues' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:project_membership) { create(:project_membership, project: project, user: user, role: "owner") }
    let!(:connector) { create(:organization_connector, :jira, organization: organization) }

    before do
      project.project_settings.create!(key: 'jira_connector_id', value: connector.id.to_s)
      project.project_settings.create!(key: 'jira_project_key', value: 'SCRUM')
      allow(JiraSyncJob).to receive(:perform_later)
    end

    it 'enqueues the sync job and returns 202 with queued: true' do
      authenticated_post "/api/v1/projects/#{project.id}/sync_issues", user: user

      expect(response).to have_http_status(:accepted)
      expect(json_data[:queued]).to be true
      expect(JiraSyncJob).to have_received(:perform_later).with(connector.id, 'sync', project_id: project.id)
    end

    it 'returns 422 when no Jira project is linked' do
      project.project_settings.find_by(key: 'jira_connector_id')&.destroy!

      authenticated_post "/api/v1/projects/#{project.id}/sync_issues", user: user

      expect_unprocessable
    end

    it 'returns 401 without authentication' do
      post "/api/v1/projects/#{project.id}/sync_issues"

      expect_unauthorized
    end

    it 'dispatches to LinearSyncJob when a Linear project is linked' do
      linear_connector = create(:organization_connector, :linear, organization: organization)
      project.project_settings.where(key: %w[jira_connector_id jira_project_key]).destroy_all
      project.project_settings.create!(key: 'linear_connector_id', value: linear_connector.id.to_s)
      project.project_settings.create!(key: 'linear_project_id', value: 'project-1')
      allow(LinearSyncJob).to receive(:perform_later)

      authenticated_post "/api/v1/projects/#{project.id}/sync_issues", user: user

      expect(response).to have_http_status(:accepted)
      expect(LinearSyncJob).to have_received(:perform_later).with(linear_connector.id, 'sync', project_id: project.id)
    end

    it 'returns 422 when the linked connector type is not supported' do
      unsupported = create(:organization_connector, organization: organization, connector_type: 'github')
      project.project_settings.where(key: %w[jira_connector_id jira_project_key]).destroy_all
      project.project_settings.create!(key: 'jira_connector_id', value: unsupported.id.to_s)

      authenticated_post "/api/v1/projects/#{project.id}/sync_issues", user: user

      expect_unprocessable
    end
  end

  describe 'DELETE /api/v1/projects/:id/unlink_issues' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let!(:project_membership) { create(:project_membership, project: project, user: user, role: "owner") }
    let!(:connector) { create(:organization_connector, :jira, organization: organization) }

    before do
      project.project_settings.create!(key: 'jira_connector_id', value: connector.id.to_s)
      project.project_settings.create!(key: 'jira_project_key', value: 'SCRUM')
      project.update_column(:issues_synced_at, Time.current)
    end

    it 'returns 200 with unlinked: true when Jira is linked' do
      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: user

      expect_success
      expect(json_data[:unlinked]).to be true
    end

    it 'destroys all Jira ProjectSetting rows' do
      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: user

      expect(project.reload.project_settings.where(key: %w[jira_connector_id jira_project_key]).count).to eq(0)
    end

    it 'deletes all synced issues' do
      create_list(:issue, 3, project: project, organization: organization, organization_connector: connector)

      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: user

      expect(project.issues.count).to eq(0)
    end

    it 'resets issues_synced_at to nil' do
      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: user

      expect(project.reload.issues_synced_at).to be_nil
    end

    it 'returns 200 when Linear is linked' do
      linear_connector = create(:organization_connector, :linear, organization: organization)
      project.project_settings.where(key: %w[jira_connector_id jira_project_key]).destroy_all
      project.project_settings.create!(key: 'linear_connector_id', value: linear_connector.id.to_s)
      project.project_settings.create!(key: 'linear_project_id', value: 'proj-uuid')
      project.project_settings.create!(key: 'linear_project_name', value: 'Platform')
      create_list(:issue, 2, project: project, organization: organization, organization_connector: linear_connector)
      project.update_column(:issues_synced_at, Time.current)

      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: user

      expect_success
      expect(json_data[:unlinked]).to be true
      expect(project.reload.project_settings.where(key: %w[linear_connector_id linear_project_id linear_project_name]).count).to eq(0)
      expect(project.issues.count).to eq(0)
      expect(project.issues_synced_at).to be_nil
    end

    it 'is idempotent: returns 200 even when nothing is linked' do
      project.project_settings.destroy_all

      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: user

      expect_success
      expect(json_data[:unlinked]).to be true
    end

    it 'returns 403 when current user lacks update permission' do
      member_only = create(:user)
      create(:organization_membership, user: member_only, organization: organization, role: 'member')
      create(:project_membership, project: project, user: member_only, role: 'member')

      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: member_only

      expect_forbidden
    end

    it 'returns 401 without authentication' do
      delete "/api/v1/projects/#{project.id}/unlink_issues"

      expect_unauthorized
    end

    it 'returns 404 when org member has no project membership' do
      outsider = create(:user)
      create(:organization_membership, user: outsider, organization: organization, role: 'member')

      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: outsider

      expect_not_found
    end

    it 'does not touch other projects or unrelated settings' do
      other_project = create(:project, organization: organization)
      other_issue = create(:issue, project: other_project, organization: organization, organization_connector: connector)
      unrelated_setting = project.project_settings.create!(key: 'some_other_key', value: 'preserved')

      authenticated_delete "/api/v1/projects/#{project.id}/unlink_issues", user: user

      expect_success
      expect(other_project.issues.reload).to include(other_issue)
      expect(ProjectSetting.find_by(id: unrelated_setting.id)).to be_present
    end
  end

  describe 'current_user_role in response (AIX-843)' do
    let(:org_owner_user) { create(:user) }
    let(:org_member_user) { create(:user) }
    let!(:project) { create(:project, organization: organization) }

    before do
      create(:organization_membership, user: org_owner_user, organization: organization, role: 'owner')
      create(:organization_membership, user: org_member_user, organization: organization, role: 'member')
    end

    it 'returns "owner" for every project when user is org owner' do
      authenticated_get "/api/v1/organizations/#{organization.id}/projects",
                        user: org_owner_user, organization: organization
      expect_success
      project_data = json_data.find { |p| p[:id] == project.id.to_s }
      expect(project_data[:currentUserRole]).to eq('owner')
    end

    it 'returns "owner" for a project the user is project owner of' do
      create(:project_membership, user: org_member_user, project: project, role: 'owner')
      authenticated_get "/api/v1/organizations/#{organization.id}/projects",
                        user: org_member_user, organization: organization
      expect_success
      project_data = json_data.find { |p| p[:id] == project.id.to_s }
      expect(project_data[:currentUserRole]).to eq('owner')
    end

    it 'returns "member" for a project the user is project member of' do
      create(:project_membership, user: org_member_user, project: project, role: 'member')
      authenticated_get "/api/v1/organizations/#{organization.id}/projects",
                        user: org_member_user, organization: organization
      expect_success
      project_data = json_data.find { |p| p[:id] == project.id.to_s }
      expect(project_data[:currentUserRole]).to eq('member')
    end

    it 'returns "viewer" for a project the user is project viewer of' do
      create(:project_membership, user: org_member_user, project: project, role: 'viewer')
      authenticated_get "/api/v1/organizations/#{organization.id}/projects",
                        user: org_member_user, organization: organization
      expect_success
      project_data = json_data.find { |p| p[:id] == project.id.to_s }
      expect(project_data[:currentUserRole]).to eq('viewer')
    end
  end

  describe 'project viewer aggregates (card #226)' do
    let!(:project) { create(:project, organization: organization, owner: nil) }
    let(:viewer) { create(:user) }
    let(:member_user) { create(:user) }
    let(:author) { create(:user) }

    before do
      [ viewer, member_user, author ].each { |u| create(:organization_membership, user: u, organization: organization, role: 'member') }
      create(:project_membership, user: viewer, project: project, role: 'viewer')
      create(:project_membership, user: member_user, project: project, role: 'member')
      create(:tool_event, project: project, organization: organization, user: author, tool_name: 'claude_code',
             cost_usd: 0.5, tokens_in: 100, tokens_out: 50, occurred_at: 1.day.ago)
      create(:tool_event, project: project, organization: organization, user: author, tool_name: 'claude_code',
             cost_usd: 0.25, tokens_in: 10, tokens_out: 5, occurred_at: 2.days.ago)
    end

    it 'index returns the project total to a viewer' do
      authenticated_get "/api/v1/organizations/#{organization.id}/projects", user: viewer, organization: organization

      expect_success
      row = json_data.find { |p| p[:id] == project.id }
      expect(row[:eventCount]).to eq(2)
      expect(row[:totalCostUsd]).to be_within(0.001).of(0.75)
    end

    it 'index shows aggregates for the viewed project and own-only figures for a project where the user is a member' do
      other = create(:project, organization: organization, owner: nil)
      create(:project_membership, user: viewer, project: other, role: 'member')
      create(:tool_event, project: other, organization: organization, user: author, cost_usd: 9.0, occurred_at: 1.day.ago)
      create(:tool_event, project: other, organization: organization, user: viewer, cost_usd: 1.0, occurred_at: 1.day.ago)

      authenticated_get "/api/v1/organizations/#{organization.id}/projects", user: viewer, organization: organization

      expect_success
      expect(json_data.find { |p| p[:id] == project.id }[:eventCount]).to eq(2)
      expect(json_data.find { |p| p[:id] == other.id }[:eventCount]).to eq(1)
    end

    it 'show returns the project total to a viewer' do
      authenticated_get "/api/v1/projects/#{project.id}", user: viewer, organization: organization

      expect_success
      expect(json_data[:eventCount]).to eq(2)
      expect(json_data[:totalCostUsd]).to be_within(0.001).of(0.75)
    end

    it 'stats returns the project total to a viewer' do
      authenticated_get "/api/v1/projects/#{project.id}/stats", user: viewer, organization: organization

      expect_success
      expect(json_response[:totalEvents]).to eq(2)
      expect(json_response[:totalTokensIn]).to eq(110)
      expect(json_response[:totalTokensOut]).to eq(55)
      expect(json_response[:totalCost]).to be_within(0.001).of(0.75)
    end

    it 'daily_by_tool returns the tool series to a viewer' do
      authenticated_get "/api/v1/projects/#{project.id}/stats/daily_by_tool", user: viewer, organization: organization

      expect_success
      expect(response.body).to include('claude_code')
    end

    it 'keeps a plain member on own-only figures' do
      create(:tool_event, project: project, organization: organization, user: member_user, cost_usd: 0.1, occurred_at: 1.day.ago)

      authenticated_get "/api/v1/projects/#{project.id}", user: member_user, organization: organization
      expect(json_data[:eventCount]).to eq(1)

      authenticated_get "/api/v1/projects/#{project.id}/stats", user: member_user, organization: organization
      expect(json_response[:totalEvents]).to eq(1)
    end

    it 'shows a legitimate zero for a viewer of an empty project' do
      empty = create(:project, organization: organization, owner: nil)
      create(:project_membership, user: viewer, project: empty, role: 'viewer')

      authenticated_get "/api/v1/projects/#{empty.id}", user: viewer, organization: organization

      expect_success
      expect(json_data[:eventCount]).to eq(0)
    end

    it 'does not expose a project the viewer cannot view' do
      hidden = create(:project, organization: organization, owner: nil)
      create(:tool_event, project: hidden, organization: organization, user: author, occurred_at: 1.day.ago)

      authenticated_get "/api/v1/projects/#{hidden.id}", user: viewer, organization: organization
      expect(response).to have_http_status(:not_found)

      authenticated_get "/api/v1/organizations/#{organization.id}/projects", user: viewer, organization: organization
      expect(json_data.map { |p| p[:id] }).not_to include(hidden.id)
    end

    it 'returns 404 and no aggregates for a viewer whose org membership was removed' do
      OrganizationMembership.where(user: viewer, organization: organization).delete_all

      # No X-Organization-ID header: the user no longer belongs to the org, so the header would be rejected first.
      authenticated_get "/api/v1/projects/#{project.id}", user: viewer

      expect(response).to have_http_status(:not_found)
    end
  end
end
