# frozen_string_literal: true

# Staging verification data for card #326 (sidebar: favorites from other organizations).
# Idempotent; creates only "uat-326-*" rows for the shared UAT owner:
#   - project uat-326-home-project in the owner's first organization (favorited)
#   - organization uat-326-other-org-... with a deliberately long name, owner membership, and
#     project uat-326-other-project-... (favorited)
#   - personal project uat-326-personal (favorited)
# Runs with no arguments and no extra environment. Manual cleanup: remove the uat-326-* rows
# (projects, the uat-326 organization and its membership) from a console.
namespace :tasks do
  namespace :uat_326 do
    UAT_326_OWNER_EMAIL = "uat-owner@uat.insights.example.com"
    UAT_326_HOME_SLUG = "uat-326-home-project"
    UAT_326_OTHER_ORG_SLUG = "uat-326-other-org-with-a-deliberately-very-long-name"
    UAT_326_OTHER_PROJECT_SLUG = "uat-326-other-project-with-a-deliberately-very-long-name"
    UAT_326_PERSONAL_SLUG = "uat-326-personal"

    desc "Seed UAT-326 favorites in the owner's org, a second long-named org, and a personal project"
    task seed: :environment do
      email = ENV["UAT_OWNER_EMAIL"].presence || ENV["OWNER_EMAIL"].presence || UAT_326_OWNER_EMAIL
      owner = User.find_by(email: email)
      if owner.nil?
        puts "uat-326 skipped: no user #{email}"
        next
      end
      home_org = owner.organizations.where.not(slug: UAT_326_OTHER_ORG_SLUG).order(:created_at).first
      if home_org.nil?
        puts "uat-326 skipped: #{email} has no organization"
        next
      end

      ApplicationRecord.transaction do
        other_org = Organization.find_or_create_by!(slug: UAT_326_OTHER_ORG_SLUG) do |o|
          o.name = UAT_326_OTHER_ORG_SLUG
        end
        OrganizationMembership.find_or_create_by!(organization: other_org, user: owner) { |m| m.role = "owner" }

        home = Project.find_or_create_by!(organization: home_org, slug: UAT_326_HOME_SLUG) { |p| p.name = UAT_326_HOME_SLUG }
        other = Project.find_or_create_by!(organization: other_org, slug: UAT_326_OTHER_PROJECT_SLUG) { |p| p.name = UAT_326_OTHER_PROJECT_SLUG }
        personal = Project.find_or_create_by!(owner_id: owner.id, organization_id: nil, slug: UAT_326_PERSONAL_SLUG) { |p| p.name = UAT_326_PERSONAL_SLUG }

        [ home, other, personal ].each do |project|
          UserProjectFavorite.find_or_create_by!(user: owner, project: project)
        end
        puts "uat-326 seeded for #{email}: projects #{home.id}, #{other.id}, #{personal.id}; other org #{other_org.id}"
      end
    end
  end
end
