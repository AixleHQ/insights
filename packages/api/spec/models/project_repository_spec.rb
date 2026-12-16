require 'rails_helper'

RSpec.describe ProjectRepository, type: :model do
  describe 'associations' do
    it { should belong_to(:project) }
    it { should belong_to(:repository) }
  end

  describe 'validations' do
    it 'is valid with a project and repository' do
      expect(build(:project_repository)).to be_valid
    end

    it 'enforces uniqueness of repository per project' do
      link = create(:project_repository)
      dup = build(:project_repository, project: link.project, repository: link.repository)
      expect(dup).not_to be_valid
      expect(dup.errors[:repository_id]).to be_present
    end

    it 'allows the same repository to link to multiple projects' do
      repo = create(:repository)
      other_project = create(:project, organization: repo.project.organization, owner: repo.project.owner)
      link = build(:project_repository, project: other_project, repository: repo)
      expect(link).to be_valid
    end

    it 'rejects a second primary link for the same repository' do
      repo = create(:repository)
      # The repo's after_save already created a primary link for its own project.
      other_project = create(:project, organization: repo.project.organization, owner: repo.project.owner)
      second_primary = build(:project_repository, :primary, project: other_project, repository: repo)
      expect(second_primary).not_to be_valid
      expect(second_primary.errors[:is_primary]).to be_present
    end
  end

  describe 'primary link sync from Repository' do
    it 'creates a primary join row when a repository is created with a project' do
      repo = create(:repository)
      link = ProjectRepository.find_by(project_id: repo.project_id, repository_id: repo.id)
      expect(link).to be_present
      expect(link.is_primary).to be(true)
      expect(repo.linked_projects).to include(repo.project)
    end

    it 'moves the primary link when the primary project changes' do
      repo = create(:repository)
      new_project = create(:project, organization: repo.project.organization, owner: repo.project.owner)
      repo.update!(project: new_project)

      expect(ProjectRepository.primary.where(repository_id: repo.id).pluck(:project_id)).to eq([ new_project.id ])
      expect(ProjectRepository.where(repository_id: repo.id).count).to be >= 1
    end
  end

  describe 'scopes' do
    it 'separates primary and secondary links' do
      repo = create(:repository)
      secondary_project = create(:project, organization: repo.project.organization, owner: repo.project.owner)
      create(:project_repository, project: secondary_project, repository: repo, is_primary: false)

      expect(ProjectRepository.primary.where(repository_id: repo.id).count).to eq(1)
      expect(ProjectRepository.secondary.where(repository_id: repo.id).count).to eq(1)
    end
  end

  describe 'counting rule' do
    it 'a secondary link never changes the primary project or event attribution' do
      repo = create(:repository)
      org = repo.project.organization
      event = create(:tool_event, organization: org, project: repo.project, repository: repo)
      other = create(:project, organization: org)

      create(:project_repository, project: other, repository: repo, is_primary: false)

      expect(repo.reload.primary_project).to eq(repo.project)
      expect(event.reload.project_id).to eq(repo.project_id)
    end

    it 'demotes the old primary to secondary when the primary project changes' do
      repo = create(:repository)
      old_project = repo.project
      new_project = create(:project, organization: old_project.organization)

      repo.update!(project: new_project)

      expect(described_class.find_by(project: old_project, repository: repo).is_primary).to be(false)
      expect(described_class.find_by(project: new_project, repository: repo).is_primary).to be(true)
    end
  end
end
