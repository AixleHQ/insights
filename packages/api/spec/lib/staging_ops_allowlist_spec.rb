# frozen_string_literal: true

require "rails_helper"

# The dispatch workflow is the only thing that runs a staging seed. A seed that
# needs an email argument or an unset env var never starts, and Verify then has
# nothing to walk. The allowlist file is what staging-ops.yml reads. It lives in
# this package because the API test image contains packages/api and not .github.
# Keep it on the same contract as CLAUDE.md "Staging seeds".
RSpec.describe "staging ops seed allowlist" do
  let(:pattern) { Rails.root.join("config/staging_ops_allowlist.txt").read.strip }

  def allowed?(task)
    return false if task.match?(/cleanup|destroy|delete/)

    Regexp.new(pattern).match?(task)
  end

  def email_required?(body)
    code = body.gsub(/^\s*#.*$/, "")
    envs = "OWNER_EMAIL|MEMBER_EMAIL|UAT_OWNER_EMAIL|UAT_MEMBER_EMAIL"
    code.match?(/ENV\.fetch\(\s*["'](?:#{envs})["']\s*\)/) ||
      code.match?(/abort[^\n]{0,120}(?:#{envs}|[Oo]wner user not found|[Mm]ember user not found)/) ||
      code.match?(/task\s+:\w+,\s*\[\s*:owner_email\s*,\s*:member_email\s*\]/)
  end

  it "parses the workflow pattern" do
    expect(pattern).to include(":uat_seed")
    expect(pattern).to include("connection_periods:backfill")
  end

  it "accepts a seed the deploy stage can run with no surrounding shell" do
    expect(allowed?("connection_periods:uat_seed")).to be(true)
    expect(allowed?("smoke_assist:uat_seed")).to be(true)
    expect(allowed?("tasks:uat_192:seed[readonly]")).to be(true)
    expect(allowed?("connection_periods:backfill")).to be(true)
    expect(allowed?("insights:seed_source_health_states[uat-owner@uat.insights.example.com,uat-member@uat.insights.example.com]")).to be(true)
  end

  it "rejects cleanup, shell and a seed that is not on the list" do
    expect(allowed?("connection_periods:uat_cleanup")).to be(false)
    expect(allowed?("tasks:uat_223:age[delete,60]")).to be(false)
    expect(allowed?("trial_cap:report")).to be(false)
    expect(allowed?("connection_periods:backfill;id")).to be(false)
  end

  it "rejects a seed that cannot start until someone passes an email" do
    root = Rails.root.join("lib/tasks")
    offenders = Dir[root.join("**/*.rake")].select { |path| email_required?(File.read(path)) }

    expect(offenders).to be_empty, <<~MSG
      These seeds abort without an email, so staging-ops cannot run them and the walk blocks.
      Default OWNER_EMAIL / MEMBER_EMAIL / UAT_OWNER_EMAIL / UAT_MEMBER_EMAIL to
      uat-owner@uat.insights.example.com and uat-member@uat.insights.example.com,
      and name the task something:uat_seed or tasks:uat_<id>:seed with no @ in the arguments.
      #{offenders.map { |path| Pathname(path).relative_path_from(Rails.root) }.join("\n")}
    MSG
  end
end
