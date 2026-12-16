# Counting rule (US 35 / A16): an event belongs to exactly one project, the
# repository's primary project at ingest time (tool_events.project_id). A
# secondary link (is_primary: false) only makes the repository's rows visible
# in another project's by_repository breakdown. Those rows are marked `linked`
# and are never summed into that project's totals, the Team tab filter, or org
# totals, so org totals count each event once. The "counted in <project>" label
# uses the repository's current primary project.
class ProjectRepository < ApplicationRecord
  belongs_to :project
  belongs_to :repository

  validates :repository_id, uniqueness: { scope: :project_id, message: "is already linked to this project" }
  validates :is_primary, inclusion: { in: [ true, false ] }
  validate :single_primary_per_repository

  scope :primary, -> { where(is_primary: true) }
  scope :secondary, -> { where(is_primary: false) }

  private

  # Mirrors the partial unique index so a duplicate primary surfaces as a
  # validation error instead of a RecordNotUnique at save time.
  def single_primary_per_repository
    return unless is_primary

    conflict = ProjectRepository.where(repository_id: repository_id, is_primary: true)
                                .where.not(id: id)
    errors.add(:is_primary, "already set for this repository") if conflict.exists?
  end
end
