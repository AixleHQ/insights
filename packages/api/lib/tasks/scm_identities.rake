# frozen_string_literal: true

namespace :scm do
  desc "Run ScmIdentityLearningJob inline (optional org slug). It also runs daily and on every GitHub sync."
  task :learn_github_identities, [ :org_slug ] => :environment do |_t, args|
    if args[:org_slug].present?
      organization = Organization.find_by!(slug: args[:org_slug])
      ScmIdentityLearningJob.new.perform(organization.id)
    else
      ScmIdentityLearningJob.new.perform
    end
    puts "scm:learn_github_identities done (see log for per-organization counts)"
  end
end
