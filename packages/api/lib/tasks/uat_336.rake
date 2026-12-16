# frozen_string_literal: true

# Staging verification data for card #336 (Organizations list pagination).
# Gives the shared UAT member login 12 extra organizations (uat-336-org-01..12) so the
# dashboard Organizations card has more than one page at "10 / page". Idempotent; touches
# only organizations whose slug starts with "uat-336-". Runs with no arguments and no extra env.
#
#   bundle exec rails tasks:uat_336:seed
namespace :tasks do
  namespace :uat_336 do
    UAT_336_COUNT = 12
    UAT_336_DEFAULT_MEMBER_EMAIL = "uat-member@uat.insights.example.com"

    desc "Seed 12 uat-336-org-NN organizations the UAT member belongs to (idempotent)"
    task seed: :environment do
      email = ENV["UAT_MEMBER_EMAIL"].presence || ENV["MEMBER_EMAIL"].presence || UAT_336_DEFAULT_MEMBER_EMAIL
      member = User.find_by(email: email)

      if member.nil?
        puts "uat-336 skipped: member user #{email} does not exist yet (log in once, then re-run)"
        next
      end

      ApplicationRecord.transaction do
        (1..UAT_336_COUNT).each do |i|
          suffix = format("%02d", i)
          org = Organization.find_or_initialize_by(slug: "uat-336-org-#{suffix}")
          org.name = "UAT-336 Org #{suffix}"
          org.is_active = true
          org.save!
          membership = OrganizationMembership.find_or_initialize_by(organization: org, user: member)
          membership.role = "member"
          membership.save!
        end
      end
      puts "uat-336 seeded: #{UAT_336_COUNT} organizations for #{email}"
    end
  end
end
