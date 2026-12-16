# frozen_string_literal: true

require "rails_helper"

RSpec.describe Scm::ActivityQuery do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:project_a) { create(:project, organization: organization) }
  let(:project_b) { create(:project, organization: organization) }
  let(:today) { Date.current }

  before do
    create(:organization_membership, user: user, organization: organization)
    create(:organization_membership, user: other_user, organization: organization)
  end

  def commit(day:, user: nil, project: nil, tool_name: "github")
    create(:tool_event, :commit,
           organization: organization, user: user, project: project, tool_name: tool_name,
           occurred_at: day.to_time(:utc) + 12.hours)
  end

  def review(day:, user: nil, project: nil, tool_name: "github")
    create(:tool_event, :review,
           organization: organization, user: user, project: project, tool_name: tool_name,
           occurred_at: day.to_time(:utc) + 12.hours)
  end

  # A commit event carrying line stats in metadata. Pass additions/deletions/changed_files to
  # populate them; pass partial: true to simulate a budget-exhausted (unmeasured) commit.
  def commit_with_lines(day:, user: nil, project: nil, tool_name: "github",
                        additions: nil, deletions: nil, changed_files: nil, partial: false)
    metadata = { "sha" => SecureRandom.hex(20) }
    metadata["additions"] = additions unless additions.nil?
    metadata["deletions"] = deletions unless deletions.nil?
    metadata["changed_files"] = changed_files unless changed_files.nil?
    metadata["lines_partial"] = true if partial
    create(:tool_event, :commit,
           organization: organization, user: user, project: project, tool_name: tool_name,
           occurred_at: day.to_time(:utc) + 12.hours, metadata: metadata)
  end

  subject(:query) do
    described_class.new(organization: organization, start_date: today - 7, end_date: today)
  end

  describe "#commits_by_day" do
    it "counts commits per day sorted ascending" do
      commit(day: today, user: user, project: project_a)
      commit(day: today, user: other_user, project: project_b)
      commit(day: today - 2, user: user, project: project_a)

      result = query.commits_by_day

      expect(result.map { |r| r[:date] }).to eq([ (today - 2).iso8601, today.iso8601 ])
      expect(result.last).to eq(date: today.iso8601, commit_count: 2)
    end

    it "counts commits across all three SCM providers" do
      commit(day: today, user: user, project: project_a, tool_name: "github")
      commit(day: today, user: user, project: project_a, tool_name: "gitlab")
      commit(day: today, user: user, project: project_a, tool_name: "bitbucket")

      expect(query.commits_by_day.sum { |r| r[:commit_count] }).to eq(3)
    end

    it "ignores non-commit and non-SCM tool events" do
      commit(day: today, user: user, project: project_a)
      # A review event on an SCM tool — not a commit.
      create(:tool_event, organization: organization, user: user, tool_name: "github",
                          event_type: "review", occurred_at: today.to_time(:utc) + 12.hours)
      # An AI-usage completion — not a commit.
      create(:tool_event, organization: organization, user: user, tool_name: "anthropic_api",
                          event_type: "completion", occurred_at: today.to_time(:utc) + 12.hours)

      expect(query.commits_by_day.sum { |r| r[:commit_count] }).to eq(1)
    end

    it "excludes events outside the window and other orgs" do
      commit(day: today - 30, user: user, project: project_a)
      other_org = create(:organization)
      other_project = create(:project, organization: other_org)
      create(:tool_event, :commit, organization: other_org, project: other_project,
                                   occurred_at: today.to_time(:utc) + 12.hours)

      expect(query.commits_by_day).to be_empty
    end
  end

  describe "#prs_by_day" do
    it "counts PRs (event_type=review) per day sorted ascending" do
      review(day: today, user: user, project: project_a)
      review(day: today, user: other_user, project: project_b)
      review(day: today - 2, user: user, project: project_a)

      result = query.prs_by_day

      expect(result.map { |r| r[:date] }).to eq([ (today - 2).iso8601, today.iso8601 ])
      expect(result.last).to eq(date: today.iso8601, pr_count: 2)
    end

    it "ignores commit and AI-usage events" do
      review(day: today, user: user, project: project_a)
      commit(day: today, user: user, project: project_a)
      create(:tool_event, organization: organization, user: user, tool_name: "anthropic_api",
                          event_type: "completion", occurred_at: today.to_time(:utc) + 12.hours)

      expect(query.prs_by_day.sum { |r| r[:pr_count] }).to eq(1)
    end
  end

  describe "#lines_by_day" do
    it "sums changed lines per day and flags partial days" do
      commit_with_lines(day: today, user: user, project: project_a, additions: 30, deletions: 10)
      commit_with_lines(day: today, user: user, project: project_a, additions: 5, deletions: 5)
      commit_with_lines(day: today - 2, user: user, project: project_a, additions: 1, deletions: 0,
                        partial: true)

      by_date = query.lines_by_day.index_by { |r| r[:date] }
      expect(by_date[today.iso8601]).to include(line_count: 50, partial: false)
      expect(by_date[(today - 2).iso8601]).to include(line_count: 1, partial: true)
    end

    it "counts a merge commit (explicit zero + parent_count) as a commit with no lines: 14 lines over 3 commits" do
      commit_with_lines(day: today, user: user, project: project_a, additions: 2, deletions: 0)
      commit_with_lines(day: today, user: user, project: project_a, additions: 12, deletions: 0)
      merge = commit_with_lines(day: today, user: user, project: project_a, additions: 0, deletions: 0)
      merge.update!(metadata: merge.metadata.merge("parent_count" => 2))

      expect(query.lines_by_day.first).to include(line_count: 14, partial: false)
      expect(query.lines_by_user.first).to include(changed_lines: 14, commit_count: 3)
      expect(query.lines_by_project.first).to include(changed_lines: 14)
    end

    it "treats commits without line metadata as zero, never nil" do
      commit(day: today, user: user, project: project_a)

      expect(query.lines_by_day).to eq([ { date: today.iso8601, line_count: 0, partial: false } ])
    end
  end

  describe "#commits_by_day_by_user" do
    it "counts per (day, user) with member name/email, excluding nil-user rows" do
      commit(day: today, user: user, project: project_a)
      commit(day: today, user: user, project: project_a)
      commit(day: today, user: other_user, project: project_a)
      commit(day: today, user: nil, project: project_a)

      result = query.commits_by_day_by_user
      by_user = result.group_by { |r| r[:user_id] }

      expect(by_user.keys).to contain_exactly(user.id, other_user.id)
      expect(by_user[user.id].first).to include(name: user.name, email: user.email, commit_count: 2)
    end
  end

  describe "#commits_by_day_by_project" do
    it "counts per (day, project) with project name/slug, excluding nil-project rows" do
      commit(day: today, user: user, project: project_a)
      commit(day: today, user: user, project: project_a)
      commit(day: today, user: user, project: project_b)
      commit(day: today, user: user, project: nil)

      result = query.commits_by_day_by_project
      by_project = result.group_by { |r| r[:project_id] }

      expect(by_project.keys).to contain_exactly(project_a.id, project_b.id)
      expect(by_project[project_a.id].first).to include(name: project_a.name, slug: project_a.slug, commit_count: 2)
    end
  end

  describe "window totals and buckets" do
    before do
      commit(day: today, user: user, project: project_a)
      commit(day: today - 1, user: user, project: project_a)
      commit(day: today, user: other_user, project: project_b)
      commit(day: today, user: nil, project: project_a)       # unattributed
      commit(day: today, user: user, project: nil)            # no project
    end

    it "#commits_by_user totals per member sorted by count desc" do
      # user: 2 on project_a + 1 no-project = 3; other_user: 1. Unattributed (nil user) excluded.
      result = query.commits_by_user
      expect(result.first).to include(user_id: user.id, commit_count: 3)
      expect(result.map { |r| r[:user_id] }).to contain_exactly(user.id, other_user.id)
    end

    it "#commits_by_project totals per project sorted by count desc" do
      # project_a: 2 attributed + 1 unattributed(nil user) = 3; project_b: 1. No-project excluded.
      result = query.commits_by_project
      expect(result.first).to include(project_id: project_a.id, commit_count: 3)
      expect(result.map { |r| r[:project_id] }).to contain_exactly(project_a.id, project_b.id)
    end

    it "#unattributed_commits counts nil-user rows (not dropped)" do
      expect(query.unattributed_commits).to eq(1)
    end

    it "#no_project_commits counts nil-project rows (not dropped)" do
      expect(query.no_project_commits).to eq(1)
    end
  end

  describe "filters" do
    before do
      commit(day: today, user: user, project: project_a)
      commit(day: today, user: other_user, project: project_b)
    end

    it "narrows to a single project when project_id is given" do
      # Make user a contributor so the row stays under their name rather than
      # folding into Unattributed (AIX-861).
      create(:project_membership, user: user, project: project_a, role: "member")

      scoped = described_class.new(organization: organization, start_date: today - 7,
                                   end_date: today, project_id: project_a.id)
      expect(scoped.commits_by_day.sum { |r| r[:commit_count] }).to eq(1)
      expect(scoped.commits_by_user.map { |r| r[:user_id] }).to eq([ user.id ])
    end

    it "narrows to a single user when user_id is given" do
      scoped = described_class.new(organization: organization, start_date: today - 7,
                                   end_date: today, user_id: other_user.id)
      expect(scoped.commits_by_day.sum { |r| r[:commit_count] }).to eq(1)
    end
  end

  describe "commit cost guard" do
    it "never treats commit cost_usd as spend (commits are activity)" do
      # Even if a commit row somehow carried a non-zero cost, the activity query must only
      # count rows — it exposes no cost sum. This asserts the guard structurally.
      commit(day: today, user: user, project: project_a)
      create(:tool_event, :commit, organization: organization, user: user, project: project_a,
                                   cost_usd: 99.0, occurred_at: today.to_time(:utc) + 12.hours)

      expect(query.commits_by_day.sum { |r| r[:commit_count] }).to eq(2)
      expect(query).not_to respond_to(:total_cost_usd)
      expect(query.commits_by_day.first).not_to have_key(:cost_usd)
    end
  end

  describe "enum-drift safety" do
    it "does not raise when an SCM tool_name is absent from the live enum" do
      stub_const("Scm::ActivityQuery::SCM_TOOL_NAMES", %w[github not_a_real_enum_value])
      commit(day: today, user: user, project: project_a, tool_name: "github")

      expect { query.commits_by_day }.not_to raise_error
      expect(query.commits_by_day.sum { |r| r[:commit_count] }).to eq(1)
    end
  end

  describe "AIX-861 non-contributor masking (project-scoped)" do
    let(:contributor) { create(:user) }
    let(:non_contributor) { create(:user) }

    before do
      create(:organization_membership, user: contributor, organization: organization)
      create(:organization_membership, user: non_contributor, organization: organization)
      create(:project_membership, user: contributor, project: project_a, role: "member")
      commit(day: today, user: contributor, project: project_a)
      commit(day: today, user: non_contributor, project: project_a)
    end

    subject(:scoped) do
      described_class.new(organization: organization, start_date: today - 7,
                          end_date: today, project_id: project_a.id)
    end

    it "folds non-contributor commits into an Unattributed row in commits_by_user" do
      rows = scoped.commits_by_user
      expect(rows.map { |r| r[:user_id] }).not_to include(non_contributor.id)
      unattributed = rows.find { |r| r[:name] == "Unattributed" }
      expect(unattributed[:user_id]).to be_nil
      expect(unattributed[:commit_count]).to eq(1)
      expect(rows.sum { |r| r[:commit_count] }).to eq(2)
    end

    it "folds per-day in commits_by_day_by_user" do
      rows = scoped.commits_by_day_by_user
      expect(rows.map { |r| r[:user_id] }).not_to include(non_contributor.id)
      expect(rows.sum { |r| r[:commit_count] }).to eq(2)
    end

    it "does not fold for an org-wide (no project_id) query" do
      rows = query.commits_by_user
      expect(rows.map { |r| r[:user_id] }).to include(contributor.id, non_contributor.id)
      expect(rows.find { |r| r[:name] == "Unattributed" }).to be_nil
    end
  end

  # ---- Pull requests (event_type="review") -----------------------------------------------------

  describe "legacy raw webhook PR rows" do
    it "are not counted by any PR rollup (no repository_id)" do
      review(day: today, user: user, project: project_a)
      create(:tool_event, organization: organization, user: nil, project: nil, tool_name: "github",
                          event_type: "review", repository: nil, occurred_at: today.to_time(:utc) + 12.hours)

      expect(query.prs_by_user.sum { |r| r[:pr_count] }).to eq(1)
      expect(query.unattributed_prs).to eq(0)
      expect(query.no_project_prs).to eq(0)
    end
  end

  describe "#prs_by_user" do
    it "counts review rows per member sorted by count desc, with name/email and last_pr_at" do
      review(day: today - 1, user: user, project: project_a)
      review(day: today, user: user, project: project_a, tool_name: "gitlab")
      review(day: today, user: other_user, project: project_b, tool_name: "bitbucket")
      review(day: today, user: nil, project: project_a) # unattributed — excluded here

      result = query.prs_by_user

      expect(result.first).to include(user_id: user.id, name: user.name, email: user.email,
                                      pr_count: 2)
      expect(result.first[:last_pr_at]).to eq((today.to_time(:utc) + 12.hours).iso8601)
      expect(result.map { |r| r[:user_id] }).to contain_exactly(user.id, other_user.id)
    end

    it "excludes commits, non-SCM events, other orgs and out-of-window rows" do
      review(day: today, user: user, project: project_a)
      commit(day: today, user: user, project: project_a) # not a review
      review(day: today - 30, user: user, project: project_a) # out of window
      other_org = create(:organization)
      create(:tool_event, :review, organization: other_org,
                                   occurred_at: today.to_time(:utc) + 12.hours)

      expect(query.prs_by_user.sum { |r| r[:pr_count] }).to eq(1)
    end
  end

  describe "#prs_by_project" do
    it "counts review rows per project with name/slug, excluding nil-project rows" do
      review(day: today, user: user, project: project_a)
      review(day: today, user: user, project: project_a, tool_name: "gitlab")
      review(day: today, user: other_user, project: project_b)
      review(day: today, user: user, project: nil) # no project — excluded here

      result = query.prs_by_project

      expect(result.first).to include(project_id: project_a.id, name: project_a.name,
                                      slug: project_a.slug, pr_count: 2)
      expect(result.map { |r| r[:project_id] }).to contain_exactly(project_a.id, project_b.id)
    end
  end

  describe "PR buckets" do
    before do
      review(day: today, user: user, project: project_a)
      review(day: today, user: nil, project: project_a)   # unattributed
      review(day: today, user: user, project: nil)        # no project
    end

    it "#unattributed_prs counts nil-user review rows (not dropped)" do
      expect(query.unattributed_prs).to eq(1)
    end

    it "#no_project_prs counts nil-project review rows (not dropped)" do
      expect(query.no_project_prs).to eq(1)
    end
  end

  # ---- Changed lines (event_type="commit", metadata additions/deletions) -----------------------

  describe "#lines_by_user" do
    it "sums additions/deletions per member and flags partial rows" do
      commit_with_lines(day: today, user: user, project: project_a, additions: 10, deletions: 3,
                        changed_files: 2)
      commit_with_lines(day: today, user: user, project: project_a, additions: 5, deletions: 2,
                        changed_files: 1)
      commit_with_lines(day: today, user: other_user, project: project_b, additions: 7, deletions: 0,
                        changed_files: 1)
      commit_with_lines(day: today, user: nil, project: project_a, additions: 100, deletions: 100) # unattributed — excluded

      result = query.lines_by_user
      by_user = result.index_by { |r| r[:user_id] }

      expect(by_user.keys).to contain_exactly(user.id, other_user.id)
      expect(by_user[user.id]).to include(additions: 15, deletions: 5, changed_lines: 20,
                                          commit_count: 2, partial: false)
      expect(by_user[other_user.id]).to include(additions: 7, deletions: 0, changed_lines: 7)
    end

    it "treats budget-exhausted commits as 0 lines but flips the partial flag" do
      commit_with_lines(day: today, user: user, project: project_a, additions: 10, deletions: 3,
                        changed_files: 1)
      commit_with_lines(day: today, user: user, project: project_a, partial: true) # no line fields

      row = query.lines_by_user.find { |r| r[:user_id] == user.id }

      expect(row).to include(additions: 10, deletions: 3, changed_lines: 13, commit_count: 2,
                             partial: true)
    end
  end

  describe "#lines_by_user AIX-786 non-contributor fold (project-scoped)" do
    let(:contributor) { create(:user) }
    let(:non_contributor) { create(:user) }

    before do
      create(:organization_membership, user: contributor, organization: organization)
      create(:organization_membership, user: non_contributor, organization: organization)
      create(:project_membership, user: contributor, project: project_a, role: "member")
    end

    subject(:scoped) do
      described_class.new(organization: organization, start_date: today - 7,
                          end_date: today, project_id: project_a.id)
    end

    it "folds non-contributor lines into one Unattributed row with unchanged totals" do
      commit_with_lines(day: today, user: contributor, project: project_a, additions: 10, deletions: 2)
      commit_with_lines(day: today, user: non_contributor, project: project_a, additions: 6, deletions: 4)
      commit_with_lines(day: today, user: non_contributor, project: project_a, additions: 1, deletions: 1)
      commit_with_lines(day: today, user: nil, project: project_a, additions: 100, deletions: 100)

      rows = scoped.lines_by_user

      expect(rows.map { |r| r[:user_id] }).to contain_exactly(contributor.id, nil)
      folded = rows.find { |r| r[:name] == "Unattributed" }
      expect(folded).to include(user_id: nil, email: nil, additions: 7, deletions: 5,
                                changed_lines: 12, commit_count: 2, partial: false)
      expect(rows.sum { |r| r[:changed_lines] }).to eq(24)
      expect(rows.sum { |r| r[:commit_count] }).to eq(3)
      expect(scoped.unattributed_lines).to eq(additions: 100, deletions: 100, changed_lines: 200,
                                              partial: false)
    end

    it "sorts the folded row by changed_lines like any other row" do
      commit_with_lines(day: today, user: contributor, project: project_a, additions: 1, deletions: 1)
      commit_with_lines(day: today, user: non_contributor, project: project_a, additions: 50, deletions: 0)

      expect(scoped.lines_by_user.map { |r| r[:name] }.first).to eq("Unattributed")
    end

    it "marks the folded row partial when a non-contributor row is partial; contributor stays own row" do
      commit_with_lines(day: today, user: contributor, project: project_a, additions: 3, deletions: 0,
                        partial: true)
      commit_with_lines(day: today, user: non_contributor, project: project_a, additions: 5, deletions: 0,
                        partial: true)

      rows = scoped.lines_by_user
      expect(rows.find { |r| r[:user_id] == contributor.id }).to include(partial: true)
      expect(rows.find { |r| r[:name] == "Unattributed" }).to include(partial: true)
    end

    it "keeps the folded row non-partial when only a contributor row is partial" do
      commit_with_lines(day: today, user: contributor, project: project_a, partial: true)
      commit_with_lines(day: today, user: non_contributor, project: project_a, additions: 5, deletions: 0)

      rows = scoped.lines_by_user
      expect(rows.find { |r| r[:name] == "Unattributed" }).to include(partial: false)
      expect(rows.find { |r| r[:user_id] == contributor.id }).to include(partial: true)
    end

    it "emits no Unattributed row when every author is a contributor" do
      commit_with_lines(day: today, user: contributor, project: project_a, additions: 3, deletions: 1)

      expect(scoped.lines_by_user.map { |r| r[:name] }).not_to include("Unattributed")
    end

    it "does not fold for an org-wide (no project_id) query" do
      commit_with_lines(day: today, user: contributor, project: project_a, additions: 3, deletions: 1)
      commit_with_lines(day: today, user: non_contributor, project: project_a, additions: 5, deletions: 0)

      rows = query.lines_by_user
      expect(rows.map { |r| r[:user_id] }).to contain_exactly(contributor.id, non_contributor.id)
    end
  end

  describe "#lines_by_project" do
    it "sums additions/deletions per project with name/slug and partial flag" do
      commit_with_lines(day: today, user: user, project: project_a, additions: 10, deletions: 3,
                        changed_files: 2)
      commit_with_lines(day: today, user: other_user, project: project_a, partial: true)
      commit_with_lines(day: today, user: user, project: project_b, additions: 4, deletions: 1,
                        changed_files: 1)
      commit_with_lines(day: today, user: user, project: nil, additions: 50, deletions: 50) # no project — excluded

      result = query.lines_by_project
      by_project = result.index_by { |r| r[:project_id] }

      expect(by_project.keys).to contain_exactly(project_a.id, project_b.id)
      expect(by_project[project_a.id]).to include(name: project_a.name, slug: project_a.slug,
                                                  additions: 10, deletions: 3, changed_lines: 13,
                                                  partial: true)
      expect(by_project[project_b.id]).to include(additions: 4, deletions: 1, changed_lines: 5,
                                                   partial: false)
    end
  end

  describe "line buckets" do
    before do
      commit_with_lines(day: today, user: user, project: project_a, additions: 10, deletions: 3)
      commit_with_lines(day: today, user: nil, project: project_a, additions: 8, deletions: 2) # unattributed
      commit_with_lines(day: today, user: user, project: nil, additions: 6, deletions: 1)      # no project
    end

    it "#unattributed_lines sums line stats on nil-user commits (not dropped)" do
      expect(query.unattributed_lines).to eq(additions: 8, deletions: 2, changed_lines: 10, partial: false)
    end

    it "#unattributed_lines and #no_project_lines carry partial when a bucket commit has no stats" do
      commit_with_lines(day: today, user: nil, project: nil, partial: true)

      expect(query.unattributed_lines).to include(changed_lines: 10, partial: true)
      expect(query.no_project_lines).to include(changed_lines: 7, partial: true)
    end

    it "#no_project_lines sums line stats on nil-project commits (not dropped)" do
      expect(query.no_project_lines).to eq(additions: 6, deletions: 1, changed_lines: 7, partial: false)
    end
  end

  describe "PR and line cost guard" do
    it "never exposes a cost sum for reviews or lines (both are activity)" do
      review(day: today, user: user, project: project_a)
      commit_with_lines(day: today, user: user, project: project_a, additions: 1, deletions: 1)

      expect(query).not_to respond_to(:total_cost_usd)
      expect(query.prs_by_user.first).not_to have_key(:cost_usd)
      expect(query.lines_by_user.first).not_to have_key(:cost_usd)
    end
  end

  describe "#features_by_project" do
    # Commit carrying a message (for ref parsing) and optional line stats.
    def feature_commit(message:, user: nil, project: project_a, additions: nil, deletions: nil, partial: false)
      meta = { "sha" => SecureRandom.hex(20), "message" => message }
      meta["additions"] = additions unless additions.nil?
      meta["deletions"] = deletions unless deletions.nil?
      meta["lines_partial"] = true if partial
      create(:tool_event, :commit, organization: organization, user: user, project: project,
                                   occurred_at: today.to_time(:utc) + 12.hours, metadata: meta)
    end

    def feature_pr(title:, user: nil, project: project_a)
      create(:tool_event, :review, organization: organization, user: user, project: project,
                                   occurred_at: today.to_time(:utc) + 12.hours,
                                   metadata: { "pr_number" => rand(1..9999), "pr_title" => title })
    end

    it "rolls up commits, PRs and lines per ticket ref" do
      feature_commit(message: "feat: [AIX-781] a", user: user, additions: 100, deletions: 20)
      feature_commit(message: "[AIX-781] b", user: user, additions: 30, deletions: 10)
      feature_pr(title: "[AIX-781] PR", user: user)
      feature_commit(message: "fix: [AIX-640] c", user: other_user, additions: 5, deletions: 5)

      rows = query.features_by_project(project_a.id)
      first = rows.find { |r| r[:ref] == "AIX-781" }

      expect(first).to include(ref: "AIX-781", commits: 2, prs: 1,
                               additions: 130, deletions: 30, changed_lines: 160, lines_partial: false)
      expect(rows.map { |r| r[:ref] }).to eq(%w[AIX-781 AIX-640]) # sorted by activity desc
    end

    it "flags lines_partial when any contributing commit was budget-exhausted" do
      feature_commit(message: "[AIX-900] x", user: user, additions: 10, deletions: 0)
      feature_commit(message: "[AIX-900] y", user: user, partial: true)

      row = query.features_by_project(project_a.id).first
      expect(row[:lines_partial]).to be(true)
      expect(row[:changed_lines]).to eq(10)
    end

    it "lists participants with exact per-user commit/PR counts" do
      feature_commit(message: "[AIX-1] a", user: user)
      feature_pr(title: "[AIX-1] p", user: user)
      feature_commit(message: "[AIX-1] b", user: other_user)

      participants = query.features_by_project(project_a.id).first[:participants]
      expect(participants.size).to eq(2)
      expect(participants.first).to include(user_id: user.id, commits: 1, prs: 1)
    end

    it "constrains refs to allowed_keys when provided" do
      feature_commit(message: "[AIX-1] keep; OTHER-9 drop", user: user)
      rows = query.features_by_project(project_a.id, allowed_keys: %w[AIX])
      expect(rows.map { |r| r[:ref] }).to eq(%w[AIX-1])
    end

    it "ignores events from other projects" do
      feature_commit(message: "[AIX-1] here", user: user, project: project_a)
      feature_commit(message: "[AIX-2] elsewhere", user: user, project: project_b)
      expect(query.features_by_project(project_a.id).map { |r| r[:ref] }).to eq(%w[AIX-1])
    end

    it "carries no spend or cost fields" do
      feature_commit(message: "[AIX-1] a", user: user)
      row = query.features_by_project(project_a.id).first
      expect(row.keys).not_to include(:spend_usd, :spend_is_estimate)
    end
  end
end
