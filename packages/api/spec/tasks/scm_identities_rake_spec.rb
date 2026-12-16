# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "scm:learn_github_identities" do
  # Other task specs call load_tasks unguarded, which registers this task's action twice. Reset it
  # to exactly the definition in the rake file so invocation counts are deterministic.
  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?("environment")
    Rake::Task["scm:learn_github_identities"].clear if Rake::Task.task_defined?("scm:learn_github_identities")
    load Rails.root.join("lib/tasks/scm_identities.rake")
  end

  before { Rake::Task["scm:learn_github_identities"].reenable }

  it "runs the learning job inline for the given organization" do
    organization = create(:organization)
    job = instance_double(ScmIdentityLearningJob, perform: nil)
    allow(ScmIdentityLearningJob).to receive(:new).and_return(job)

    expect { Rake::Task["scm:learn_github_identities"].invoke(organization.slug) }.to output.to_stdout

    expect(job).to have_received(:perform).with(organization.id)
  end

  it "runs the learning job for all GitHub organizations without a slug" do
    job = instance_double(ScmIdentityLearningJob, perform: nil)
    allow(ScmIdentityLearningJob).to receive(:new).and_return(job)

    expect { Rake::Task["scm:learn_github_identities"].invoke }.to output.to_stdout

    expect(job).to have_received(:perform).with(no_args)
  end
end
