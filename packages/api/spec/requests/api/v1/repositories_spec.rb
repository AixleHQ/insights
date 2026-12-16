# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Api::V1::Repositories', type: :request do
  let(:admin) { create(:user) }
  let(:member) { create(:user) }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization, owner: nil) }
  let(:connector) { create(:organization_connector, organization: organization, connector_type: 'github') }
  let!(:admin_org_membership) { create(:organization_membership, user: admin, organization: organization) }
  let!(:member_org_membership) { create(:organization_membership, user: member, organization: organization) }
  let!(:admin_project_membership) { create(:project_membership, user: admin, project: project, role: "owner") }
  let!(:member_project_membership) { create(:project_membership, user: member, project: project, role: 'member') }
  let!(:repository) { create(:repository, project: project, organization_connector: connector) }

  describe 'GET /api/v1/projects/:project_id/repositories' do
    it 'returns all repositories for the project' do
      authenticated_get "/api/v1/projects/#{project.id}/repositories", user: member

      expect_success
      expect(json_data.length).to eq(1)
      expect(json_data.first[:id]).to eq(repository.id)
    end

    it 'flags primary-owned repositories with isPrimary true' do
      authenticated_get "/api/v1/projects/#{project.id}/repositories", user: member

      expect_success
      expect(json_data.first[:isPrimary]).to be(true)
    end

    it 'includes repositories linked from another project as non-primary' do
      other_project = create(:project, organization: organization, owner: nil)
      shared_repo = create(:repository, project: other_project, organization_connector: connector, external_id: 'shared-idx')
      create(:project_repository, project: project, repository: shared_repo, is_primary: false)

      authenticated_get "/api/v1/projects/#{project.id}/repositories", user: member

      expect_success
      row = json_data.find { |r| r[:id] == shared_repo.id }
      expect(row).to be_present
      expect(row[:isPrimary]).to be(false)
    end

    it 'filters by private status' do
      public_repo = create(:repository, project: project, organization_connector: connector, is_private: false)

      authenticated_get "/api/v1/projects/#{project.id}/repositories",
                        user: member,
                        params: { private: 'false' }

      expect_success
      ids = json_data.map { |r| r[:id] }
      expect(ids).to include(public_repo.id)
    end

    it 'serializes a repository whose connector resolves to nil without 500ing (AIX-858)' do
      # NOT NULL + RESTRICT FK rules out a dangling row, but the association can
      # still read back nil under a concurrent connector delete / replica lag.
      # Previously the serializer crashed on nil#is_active, 500ing the whole index.
      allow_any_instance_of(Repository).to receive(:organization_connector).and_return(nil)

      authenticated_get "/api/v1/projects/#{project.id}/repositories", user: member

      expect_success
      serialized = json_data.find { |r| r[:id] == repository.id }
      expect(serialized[:provider]).to eq('local')
      expect(serialized[:isActive]).to be(true)
    end
  end

  describe 'GET /api/v1/projects/:project_id/repositories/:id' do
    it 'returns the repository' do
      authenticated_get "/api/v1/projects/#{project.id}/repositories/#{repository.id}", user: member

      expect_success
      expect(json_data[:id]).to eq(repository.id)
      expect(json_data[:provider]).to eq('github')
    end
  end

  describe 'POST /api/v1/projects/:project_id/repositories' do
    it 'creates a repository as project admin' do
      authenticated_post "/api/v1/projects/#{project.id}/repositories",
                         user: admin,
                         params: {
                           organization_connector_id: connector.id,
                           external_id: '12345',
                           name: 'new-repo',
                           full_name: 'org/new-repo',
                           url: 'https://github.com/org/new-repo'
                         }

      expect_created
      expect(json_data[:name]).to eq('new-repo')
    end

    it 'returns 403 for non-admins' do
      authenticated_post "/api/v1/projects/#{project.id}/repositories",
                         user: member,
                         params: {
                           organization_connector_id: connector.id,
                           external_id: '12345',
                           name: 'new-repo',
                           full_name: 'org/new-repo'
                         }

      expect_forbidden
    end

    it 'links an existing org-level repository to the project' do
      existing_repo = create(:repository, project: nil, organization_connector: connector, external_id: '12345')

      expect {
        authenticated_post "/api/v1/projects/#{project.id}/repositories",
                           user: admin,
                           params: {
                             organization_connector_id: connector.id,
                             external_id: '12345',
                             name: existing_repo.name,
                             full_name: existing_repo.full_name,
                             url: existing_repo.url
                           }
      }.not_to change(Repository, :count)

      expect_created
      expect(existing_repo.reload.project_id).to eq(project.id)
    end

    it 'links a repository already owned by another project as a secondary (visibility) link' do
      other_project = create(:project, organization: organization, owner: nil)
      create(:project_membership, user: admin, project: other_project, role: "owner")
      existing_repo = create(:repository, project: other_project, organization_connector: connector, external_id: '12345')

      expect {
        authenticated_post "/api/v1/projects/#{project.id}/repositories",
                           user: admin,
                           params: {
                             organization_connector_id: connector.id,
                             external_id: existing_repo.external_id,
                             name: existing_repo.name,
                             full_name: existing_repo.full_name,
                             url: existing_repo.url
                           }
      }.not_to change(Repository, :count)

      expect_created
      # Primary attribution is untouched — the repo still belongs to other_project.
      expect(existing_repo.reload.project_id).to eq(other_project.id)
      link = ProjectRepository.find_by(project_id: project.id, repository_id: existing_repo.id)
      expect(link).to be_present
      expect(link.is_primary).to be(false)
    end

    it 'is idempotent when re-linking the same repository to the project' do
      other_project = create(:project, organization: organization, owner: nil)
      existing_repo = create(:repository, project: other_project, organization_connector: connector, external_id: '12345')
      create(:project_repository, project: project, repository: existing_repo, is_primary: false)

      expect {
        authenticated_post "/api/v1/projects/#{project.id}/repositories",
                           user: admin,
                           params: {
                             organization_connector_id: connector.id,
                             external_id: existing_repo.external_id,
                             name: existing_repo.name,
                             full_name: existing_repo.full_name,
                             url: existing_repo.url
                           }
      }.not_to change { ProjectRepository.where(project_id: project.id, repository_id: existing_repo.id).count }

      expect_created
    end
  end

  # AIX-453 TASK 5 — attach a local git remote (no connector) to a project.
  describe 'POST /api/v1/projects/:project_id/repositories (local git remote)' do
    let(:remote) { 'git@github.com:org/local-attached.git' }
    let(:normalized) { Project.normalize_git_remote(remote) }

    it 'creates a connector-less repository from a git_remote_url as project admin' do
      expect {
        authenticated_post "/api/v1/projects/#{project.id}/repositories",
                           user: admin,
                           params: { git_remote_url: remote, name: 'local-attached', full_name: 'org/local-attached' }
      }.to change(Repository, :count).by(1)

      expect_created
      created = Repository.find(json_data[:id])
      expect(created.organization_connector_id).to be_nil
      expect(created.project_id).to eq(project.id)
      expect(created.organization_id).to eq(organization.id)
      expect(created.git_remote_url).to eq(normalized)
      expect(json_data[:provider]).to eq('local')
    end

    it 'normalizes the remote so it resolves via lookup afterwards' do
      authenticated_post "/api/v1/projects/#{project.id}/repositories",
                         user: admin,
                         params: { git_remote_url: 'https://github.com/org/local-attached/', name: 'x', full_name: 'org/local-attached' }

      expect_created
      expect(Repository.find(json_data[:id]).git_remote_url).to eq(normalized)
    end

    it 'records a repository.linked audit log entry' do
      expect {
        authenticated_post "/api/v1/projects/#{project.id}/repositories",
                           user: admin,
                           params: { git_remote_url: remote, name: 'local-attached', full_name: 'org/local-attached' }
      }.to change { project.project_audit_logs.where(action: 'repository.linked').count }.by(1)

      log = project.project_audit_logs.where(action: 'repository.linked').last
      expect(log.tracked_changes['git_remote_url']).to eq(normalized)
      expect(log.tracked_changes['source']).to eq('local')
    end

    it 'links the remote as a secondary visibility link when it already exists in the same org scope' do
      other_project = create(:project, organization: organization, owner: nil)
      create(:project_membership, user: admin, project: other_project, role: 'owner')
      existing = create(:repository, :local, organization: organization, project: other_project, git_remote_url: normalized)

      expect {
        authenticated_post "/api/v1/projects/#{project.id}/repositories",
                           user: admin,
                           params: { git_remote_url: remote, name: 'local-attached', full_name: 'org/local-attached' }
      }.not_to change(Repository, :count)

      expect_created
      expect(existing.reload.project_id).to eq(other_project.id)
      link = ProjectRepository.find_by(project_id: project.id, repository_id: existing.id)
      expect(link).to be_present
      expect(link.is_primary).to be(false)
    end

    it 'returns 403 for non-admins' do
      authenticated_post "/api/v1/projects/#{project.id}/repositories",
                         user: member,
                         params: { git_remote_url: remote, name: 'local-attached', full_name: 'org/local-attached' }

      expect_forbidden
    end

    it 'lists both connector and local repositories' do
      local = create(:repository, :local, organization: organization, project: project,
                     git_remote_url: 'https://github.com/org/listed-local')

      authenticated_get "/api/v1/projects/#{project.id}/repositories", user: member

      expect_success
      providers = json_data.map { |r| r[:provider] }
      expect(providers).to include('github', 'local')
      expect(json_data.map { |r| r[:id] }).to include(local.id)
    end

    it 'unlinks a local repository via DELETE' do
      local = create(:repository, :local, organization: organization, project: project,
                     git_remote_url: 'https://github.com/org/to-unlink')

      authenticated_delete "/api/v1/projects/#{project.id}/repositories/#{local.id}", user: admin

      expect_no_content
    end

    it 'records a repository.unlinked audit log entry on DELETE' do
      local = create(:repository, :local, organization: organization, project: project,
                     git_remote_url: 'https://github.com/org/to-audit-unlink')

      expect {
        authenticated_delete "/api/v1/projects/#{project.id}/repositories/#{local.id}", user: admin
      }.to change { project.project_audit_logs.where(action: 'repository.unlinked').count }.by(1)

      log = project.project_audit_logs.where(action: 'repository.unlinked').last
      expect(log.tracked_changes['git_remote_url']).to eq('https://github.com/org/to-audit-unlink')
      expect(log.tracked_changes['source']).to eq('local')
    end
  end

  describe 'PATCH /api/v1/projects/:project_id/repositories/:id' do
    it 'updates the repository as project admin' do
      authenticated_patch "/api/v1/projects/#{project.id}/repositories/#{repository.id}",
                          user: admin,
                          params: { default_branch: 'develop' }

      expect_success
      expect(json_data[:defaultBranch]).to eq('develop')
    end
  end

  describe 'DELETE /api/v1/projects/:project_id/repositories/:id' do
    it 'deletes the repository as project admin' do
      authenticated_delete "/api/v1/projects/#{project.id}/repositories/#{repository.id}", user: admin

      expect_no_content
      expect(Repository.find_by(id: repository.id)).to be_nil
    end

    it 'removes only the secondary link, keeping the repository and its primary link' do
      other_project = create(:project, organization: organization, owner: nil)
      shared_repo = create(:repository, project: other_project, organization_connector: connector, external_id: 'shared-1')
      create(:project_repository, project: project, repository: shared_repo, is_primary: false)

      authenticated_delete "/api/v1/projects/#{project.id}/repositories/#{shared_repo.id}", user: admin

      expect_no_content
      expect(Repository.find_by(id: shared_repo.id)).to be_present
      expect(ProjectRepository.find_by(project_id: project.id, repository_id: shared_repo.id)).to be_nil
      expect(ProjectRepository.find_by(project_id: other_project.id, repository_id: shared_repo.id, is_primary: true)).to be_present
    end

    it 'records a repository.link_removed audit log when removing a secondary link' do
      other_project = create(:project, organization: organization, owner: nil)
      shared_repo = create(:repository, project: other_project, organization_connector: connector, external_id: 'shared-2')
      create(:project_repository, project: project, repository: shared_repo, is_primary: false)

      expect {
        authenticated_delete "/api/v1/projects/#{project.id}/repositories/#{shared_repo.id}", user: admin
      }.to change { project.project_audit_logs.where(action: 'repository.link_removed').count }.by(1)
    end

    it 'refuses to delete a primary repository while secondary links exist' do
      other_project = create(:project, organization: organization, owner: nil)
      create(:project_repository, project: other_project, repository: repository, is_primary: false)

      authenticated_delete "/api/v1/projects/#{project.id}/repositories/#{repository.id}", user: admin

      expect(response).to have_http_status(:conflict)
      expect(Repository.find_by(id: repository.id)).to be_present
    end
  end

  describe 'POST /api/v1/projects/:project_id/repositories/:id/sync' do
    it 'enqueues the organization connector sync job' do
      expect do
        authenticated_post "/api/v1/projects/#{project.id}/repositories/#{repository.id}/sync", user: admin
      end.to have_enqueued_job(GithubSyncJob).with(connector.id)

      expect_success
      expect(connector.reload.status).to eq('testing')
    end
  end

  # SECURITY: AIX-368 — BOLA cross-tenant access prevention
  context "when accessing another organization's project" do
    let(:org_b) { create(:organization) }
    let(:org_b_project) { create(:project, organization: org_b, owner: nil) }
    let(:org_b_connector) { create(:organization_connector, organization: org_b, connector_type: "github") }
    let!(:org_b_repo) { create(:repository, project: org_b_project, organization_connector: org_b_connector) }

    it "returns 404 when listing repositories of another org's project" do
      authenticated_get "/api/v1/projects/#{org_b_project.id}/repositories", user: admin

      expect_not_found
    end

    it "returns 404 when showing a repository from another org's project" do
      authenticated_get "/api/v1/projects/#{org_b_project.id}/repositories/#{org_b_repo.id}", user: admin

      expect_not_found
    end

    it "returns 404 when creating a repository in another org's project" do
      authenticated_post "/api/v1/projects/#{org_b_project.id}/repositories",
                         user: admin,
                         params: { organization_connector_id: org_b_connector.id, external_id: "999", name: "x" }

      expect_not_found
    end
  end
end
