class Repository < ApplicationRecord
  belongs_to :project, optional: true
  belongs_to :organization_connector, optional: true
  belongs_to :organization, optional: true
  belongs_to :owner, class_name: "User", optional: true
  has_many :project_repositories, dependent: :destroy
  has_many :linked_projects, through: :project_repositories, source: :project
  # Historical tool events (tokens/cost) must outlive the repository — nullify
  # rather than block/destroy, so disconnecting a connector never loses
  # already-synced usage history (AIX-465).
  has_many :tool_events, class_name: "ToolEvent", dependent: :nullify

  validates :name, presence: true
  validates :full_name, presence: true

  # A repository originates from either a VCS connector (external_id) or a local
  # git remote (git_remote_url) — never neither.
  validates :external_id, presence: true, uniqueness: { scope: :organization_connector_id },
            if: :connector_backed?
  validates :git_remote_url, presence: true, unless: :connector_backed?
  validate :git_remote_url_unique_within_scope, unless: :connector_backed?

  before_validation :normalize_git_remote_url_field
  after_save :sync_primary_project_link

  scope :private_repos, -> { where(is_private: true) }
  scope :public_repos, -> { where(is_private: false) }
  scope :recently_synced, -> { where("last_sync_at > ?", 1.hour.ago) }
  scope :linked, -> { where.not(project_id: nil) }

  # The single project that owns this repository's ingested events. Attribution
  # is 1:1 on this project; additional projects link via project_repositories
  # for visibility only (AIX-457).
  def primary_project
    project
  end

  def needs_sync?
    last_sync_at.nil? || last_sync_at < 1.hour.ago
  end

  def mark_synced!
    update!(last_sync_at: Time.current)
  end

  def connector_backed?
    organization_connector_id.present? || organization_connector.present?
  end

  def provider
    # Connector is required (NOT NULL FK) but can read back nil under a concurrent
    # delete / read-replica lag — fall back to "local" rather than raise (AIX-858).
    organization_connector&.connector_type || "local"
  end

  private

  def normalize_git_remote_url_field
    return if git_remote_url.blank?

    self.git_remote_url = Project.normalize_git_remote(git_remote_url)
  end

  def git_remote_url_unique_within_scope
    return if git_remote_url.blank?

    scope =
      if organization_id.present?
        Repository.where(organization_id: organization_id, git_remote_url: git_remote_url)
      elsif owner_id.present?
        Repository.where(owner_id: owner_id, git_remote_url: git_remote_url)
      else
        return
      end

    scope = scope.where.not(id: id) if persisted?
    errors.add(:git_remote_url, :taken) if scope.exists?
  end

  # Keeps project_repositories in sync with the primary project pointer. When a
  # repository gains or changes its primary project, upsert the matching primary
  # join row and demote any stale primary link. Secondary links are untouched.
  def sync_primary_project_link
    return if project_id.blank?

    # Demote any stale primary link first so promoting/creating the new primary
    # doesn't trip the single-primary validation.
    project_repositories.where(is_primary: true).where.not(project_id: project_id).update_all(is_primary: false)

    existing = project_repositories.find_by(project_id: project_id)
    if existing
      existing.update!(is_primary: true) unless existing.is_primary?
    else
      project_repositories.create!(project_id: project_id, is_primary: true)
    end
  end
end
