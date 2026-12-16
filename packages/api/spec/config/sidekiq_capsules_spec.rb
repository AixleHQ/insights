# frozen_string_literal: true

require "rails_helper"

# AIX-423: repo_activity is drained by a dedicated Sidekiq capsule, not the
# default queue list. Replay the server config blocks and assert the capsule
# Sidekiq would actually run.
RSpec.describe "config/initializers/sidekiq_capsules.rb" do
  it "registers a repo_activity capsule with a fixed concurrency of 3" do
    config = Sidekiq::Config.new
    Sidekiq.instance_variable_get(:@config_blocks).each { |block| block.call(config) }

    capsule = config.capsules.fetch("repo_activity")
    expect(capsule.concurrency).to eq(3)
    expect(capsule.queues).to eq([ "repo_activity" ])
  end

  it "does not depend on a SidekiqRepoActivity constant (avoids boot NameError)" do
    expect { SidekiqRepoActivity }.to raise_error(NameError)
  end
end
