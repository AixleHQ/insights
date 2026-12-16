require 'rails_helper'

RSpec.describe Repository, type: :model do
  describe 'associations' do
    it { should belong_to(:project).optional }
    it { should belong_to(:organization_connector).optional }
    it { should belong_to(:organization).optional }
    it { should belong_to(:owner).class_name('User').optional }

    # Note: tool_events association uses timeseries schema, tested separately
  end

  describe 'validations' do
    it { should validate_presence_of(:name) }
    it { should validate_presence_of(:full_name) }

    context 'connector-backed repository' do
      subject { build(:repository) }

      it 'requires external_id when a connector is present' do
        subject.external_id = nil
        expect(subject).not_to be_valid
        expect(subject.errors[:external_id]).to be_present
      end

      it 'validates uniqueness of external_id per connector' do
        repo = create(:repository)
        duplicate = build(:repository, organization_connector: repo.organization_connector, external_id: repo.external_id)
        expect(duplicate).not_to be_valid
      end

      it 'does not require git_remote_url' do
        expect(build(:repository, git_remote_url: nil)).to be_valid
      end
    end

    context 'local (connector-less) repository' do
      subject { build(:repository, :local) }

      it 'is valid with git_remote_url and no connector' do
        expect(subject).to be_valid
      end

      it 'requires git_remote_url when no connector is present' do
        subject.git_remote_url = nil
        expect(subject).not_to be_valid
        expect(subject.errors[:git_remote_url]).to be_present
      end

      it 'does not require external_id' do
        subject.external_id = nil
        expect(subject).to be_valid
      end
    end
  end

  describe 'git_remote_url normalization' do
    it 'normalizes the remote via Project.normalize_git_remote before save' do
      repo = create(:repository, :local, git_remote_url: 'git@github.com:org/Norm-Repo.git')
      expect(repo.git_remote_url).to eq(Project.normalize_git_remote('git@github.com:org/Norm-Repo.git'))
    end
  end

  describe 'uniqueness of git_remote_url within scope' do
    it 'rejects a duplicate normalized remote within the same organization' do
      org = create(:organization)
      create(:repository, :local, organization: org, git_remote_url: 'https://github.com/org/dup')
      duplicate = build(:repository, :local, organization: org, git_remote_url: 'git@github.com:org/dup.git')
      expect(duplicate).not_to be_valid
    end

    it 'rejects a duplicate normalized remote within the same owner scope' do
      owner = create(:user)
      create(:repository, :personal_local, owner: owner, git_remote_url: 'https://github.com/user/dup')
      duplicate = build(:repository, :personal_local, owner: owner, git_remote_url: 'git@github.com:user/dup.git')
      expect(duplicate).not_to be_valid
    end

    it 'allows the same remote across different organizations' do
      create(:repository, :local, git_remote_url: 'https://github.com/org/shared')
      other = build(:repository, :local, git_remote_url: 'https://github.com/org/shared')
      expect(other).to be_valid
    end
  end

  describe 'scopes' do
    describe '.private_repos' do
      it 'returns only private repositories' do
        private_repo = create(:repository, :private)
        public_repo = create(:repository, is_private: false)

        expect(Repository.private_repos).to include(private_repo)
        expect(Repository.private_repos).not_to include(public_repo)
      end
    end

    describe '.public_repos' do
      it 'returns only public repositories' do
        private_repo = create(:repository, :private)
        public_repo = create(:repository, is_private: false)

        expect(Repository.public_repos).not_to include(private_repo)
        expect(Repository.public_repos).to include(public_repo)
      end
    end

    describe '.recently_synced' do
      it 'returns repositories synced within the last hour' do
        recent = create(:repository, last_sync_at: 30.minutes.ago)
        old = create(:repository, last_sync_at: 2.hours.ago)
        never = create(:repository, last_sync_at: nil)

        expect(Repository.recently_synced).to include(recent)
        expect(Repository.recently_synced).not_to include(old)
        expect(Repository.recently_synced).not_to include(never)
      end
    end

    describe '.linked' do
      it 'returns only repositories with a project' do
        linked = create(:repository)
        orphan = create(:repository, project: nil)

        expect(Repository.linked).to include(linked)
        expect(Repository.linked).not_to include(orphan)
      end
    end
  end

  describe '#needs_sync?' do
    it 'returns true when never synced' do
      repo = build(:repository, last_sync_at: nil)
      expect(repo.needs_sync?).to be true
    end

    it 'returns true when synced more than an hour ago' do
      repo = build(:repository, last_sync_at: 2.hours.ago)
      expect(repo.needs_sync?).to be true
    end

    it 'returns false when synced within the last hour' do
      repo = build(:repository, last_sync_at: 30.minutes.ago)
      expect(repo.needs_sync?).to be false
    end
  end

  describe '#mark_synced!' do
    it 'updates last_sync_at to current time' do
      repo = create(:repository)

      freeze_time do
        repo.mark_synced!
        expect(repo.last_sync_at).to eq(Time.current)
      end
    end
  end

  describe '#provider' do
    it 'returns the connector type for a connector-backed repository' do
      connector = create(:organization_connector, connector_type: 'github')
      repo = build(:repository, organization_connector: connector)
      expect(repo.provider).to eq('github')
    end

    it 'returns "local" for a connector-less repository' do
      repo = build(:repository, :local)
      expect(repo.provider).to eq('local')
    end
  end
end
