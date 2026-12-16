class Project < ApplicationRecord
  belongs_to :organization, optional: true
  belongs_to :owner, class_name: "User", optional: true
  has_many :project_memberships, dependent: :destroy
  has_many :members, through: :project_memberships, source: :user
  has_many :project_settings, dependent: :destroy
  has_many :project_connectors, dependent: :destroy
  has_many :repositories, dependent: :destroy
  has_many :project_repositories, dependent: :destroy
  has_many :linked_repositories, through: :project_repositories, source: :repository
  has_many :project_audit_logs, dependent: :destroy
  has_many :tool_events, class_name: "ToolEvent", dependent: :restrict_with_error
  has_many :issues, dependent: :destroy
  has_many :retention_purge_logs, dependent: :restrict_with_error
  has_one :retention_policy, class_name: "ProjectRetentionPolicy", dependent: :destroy

  validates :name, presence: true
  validates :slug, presence: true, format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, message: "must be lowercase alphanumeric with hyphens" }
  validates :is_active, inclusion: { in: [ true, false ] }
  validate :slug_unique_within_scope
  validate :git_remote_url_unique_within_scope
  validate :must_belong_to_org_or_owner

  after_create :create_default_retention_policy

  before_destroy :flag_as_being_destroyed, prepend: true
  before_validation :generate_slug, on: :create
  before_validation :normalize_git_remote_url_field

  attr_reader :being_destroyed

  scope :active, -> { where(is_active: true) }
  scope :organization_projects, -> { where.not(organization_id: nil) }
  scope :personal_projects, -> { where.not(owner_id: nil) }

  def personal?
    owner_id.present?
  end

  def organization_project?
    organization_id.present?
  end

  # Canonicalizes a git remote to `https://<host>/<owner>/<repo>` so that the
  # many shapes git emits (scp, ssh://, embedded credentials, ports, trailing
  # slashes, `.git`) collapse to a single comparable identity. Note: the host
  # is preserved as-is — SSH host aliases (e.g. `git@github-work:...`) cannot be
  # resolved server-side (the mapping lives in the client's ~/.ssh/config), so
  # they are handled by the host-agnostic path fallback in the lookup controller
  # and by client-side `canonicalizeGitRemote`.
  def self.normalize_git_remote(url)
    return nil if url.blank?

    normalized = url.strip
    if (match = normalized.match(%r{\A[\w.-]+@([^:/]+):(.+)\z}))
      # scp-like: [user@]host:path
      normalized = "https://#{match[1]}/#{match[2]}"
    elsif (match = normalized.match(%r{\A[a-z][a-z0-9+.\-]*://(.+)\z}i))
      # explicit scheme (ssh://, git://, http(s)://): drop scheme, userinfo, port
      rest = match[1].sub(%r{\A[^/@]+@}, "")
      host, _, path = rest.partition("/")
      host = host.sub(/:\d+\z/, "")
      normalized = "https://#{host}/#{path}"
    end

    normalized = normalized.downcase.sub(%r{/+\z}, "")
    normalized.delete_suffix(".git").sub(%r{/+\z}, "")
  end

  # Path identity (`<owner>/<repo>`) of a normalized remote, host-agnostic.
  # Used as a fallback so SSH host aliases / host variants still resolve.
  def self.git_remote_path(normalized)
    return nil if normalized.blank?
    normalized.sub(%r{\Ahttps://[^/]+/}, "").presence
  end

  private

  def normalize_git_remote_url_field
    self.git_remote_url = self.class.normalize_git_remote(git_remote_url)
  end

  def create_default_retention_policy
    create_retention_policy!
  end

  def flag_as_being_destroyed
    @being_destroyed = true
  end

  def generate_slug
    return if slug.present?
    self.slug = name.to_s.parameterize
  end

  # Runs after generate_slug, so slug is already set. Mirrors the DB-level unique
  # indexes on (organization_id, slug) / (owner_id, slug) so a duplicate name
  # surfaces as a :name error instead of falling through to a RecordNotUnique
  # at save time (which the controller could only attribute to git_remote_url).
  def slug_unique_within_scope
    return if slug.blank?

    if organization_id.present?
      conflict = Project.where(organization_id: organization_id, slug: slug).where.not(id: id).first
      return unless conflict

      errors.add(:name, "is already taken in this organization")
    elsif owner_id.present?
      conflict = Project.where(owner_id: owner_id, slug: slug).where.not(id: id).first
      return unless conflict

      errors.add(:name, "is already taken on your account")
    end
  end

  # Runs after normalize_git_remote_url_field, so git_remote_url is already canonical.
  def git_remote_url_unique_within_scope
    return if git_remote_url.blank?

    if organization_id.present?
      conflict = Project.where(organization_id: organization_id, git_remote_url: git_remote_url)
                        .where.not(id: id).first
      return unless conflict

      errors.add(:git_remote_url,
                 "is already linked to project \"#{conflict.name}\" in this organization")
    elsif owner_id.present?
      conflict = Project.where(owner_id: owner_id, git_remote_url: git_remote_url)
                        .where.not(id: id).first
      return unless conflict

      errors.add(:git_remote_url,
                 "is already linked to project \"#{conflict.name}\" on your account")
    end
  end

  def must_belong_to_org_or_owner
    if organization_id.blank? && owner_id.blank?
      errors.add(:base, "Project must belong to an organization or have an owner")
    elsif organization_id.present? && owner_id.present?
      errors.add(:base, "Project cannot belong to both an organization and have a personal owner")
    end
  end
end
