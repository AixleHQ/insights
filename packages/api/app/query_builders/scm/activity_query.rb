# frozen_string_literal: true

module Scm
  # Read-only rollups of source-control commit activity over timeseries.tool_events, scoped to
  # an org and period. Commits are tool_events with event_type='commit' and tool_name IN
  # (github, gitlab, bitbucket), already carrying user_id and project_id from ingest.
  #
  # Commits are ACTIVITY, not spend: this query only ever COUNTs rows, never sums cost_usd.
  # The same rule extends to pull requests (event_type='review') and changed lines (summed from
  # commit metadata additions/deletions): both are activity, never a dollar amount.
  class ActivityQuery
    # Source-control tools whose commit events we count. Intersected with the live pg_enum
    # (same drift guard as UsageAdapter): a value absent from the enum breaks the whole query.
    SCM_TOOL_NAMES = %w[github gitlab bitbucket].freeze

    def initialize(organization:, start_date:, end_date:, project_id: nil, user_id: nil)
      @organization = organization
      @start_date = start_date.to_date
      @end_date = end_date.to_date
      @project_id = project_id
      @user_id = user_id
    end

    # Org-wide commit counts per day: { date:, commit_count: }[] sorted ascending.
    def commits_by_day
      base
        .group(Arel.sql("DATE(occurred_at)"))
        .pluck(Arel.sql("DATE(occurred_at)"), Arel.sql("COUNT(*)"))
        .map { |day, count| { date: day.to_date.iso8601, commit_count: count.to_i } }
        .sort_by { |row| row[:date] }
    end

    # Org-wide PR counts per day: { date:, pr_count: }[] sorted ascending. "PR" == event_type
    # 'review'. Mirrors #commits_by_day for the Cost × PRs overlay series (activity, not spend).
    def prs_by_day
      review_base
        .group(Arel.sql("DATE(occurred_at)"))
        .pluck(Arel.sql("DATE(occurred_at)"), Arel.sql("COUNT(*)"))
        .map { |day, count| { date: day.to_date.iso8601, pr_count: count.to_i } }
        .sort_by { |row| row[:date] }
    end

    # Org-wide changed-line counts per day: { date:, line_count:, partial: }[] sorted ascending.
    # Lines are summed from commit-event metadata additions/deletions; a day with any budget-
    # exhausted commit (lines_partial) is flagged :partial so the chart can show it as a floor.
    def lines_by_day
      base
        .group(Arel.sql("DATE(occurred_at)"))
        .pluck(Arel.sql("DATE(occurred_at)"),
               Arel.sql(line_sum_sql("additions")),
               Arel.sql(line_sum_sql("deletions")),
               Arel.sql(LINES_PARTIAL_SQL))
        .map do |day, additions, deletions, partial|
          { date: day.to_date.iso8601, line_count: additions.to_i + deletions.to_i,
            partial: partial || false }
        end
        .sort_by { |row| row[:date] }
    end

    # Per (day, user) commit counts with the member's name/email. Rows with user_id IS NULL
    # are excluded here and surfaced via #unattributed_commits (never dropped silently).
    # AIX-861: when project-scoped, non-contributor authors fold into a per-day
    # Unattributed row.
    def commits_by_day_by_user
      rows = base
        .where.not(user_id: nil)
        .group(Arel.sql("DATE(occurred_at)"), :user_id)
        .pluck(Arel.sql("DATE(occurred_at)"), :user_id, Arel.sql("COUNT(*)"))

      users_by_id = User.where(id: rows.map { |r| r[1] }).index_by(&:id)
      mapped = rows.map do |day, user_id, count|
        user = users_by_id[user_id]
        { date: day.to_date.iso8601, user_id: user_id, name: user&.name || "Unknown",
          email: user&.email, commit_count: count.to_i }
      end

      mapped = fold_per_day_non_contributors(mapped) if project_id.present?
      mapped.sort_by { |row| [ row[:date], -row[:commit_count] ] }
    end

    # Per (day, project) commit counts with the project's name/slug. Rows with
    # project_id IS NULL are excluded here and surfaced via #no_project_commits.
    def commits_by_day_by_project
      rows = base
        .where.not(project_id: nil)
        .group(Arel.sql("DATE(occurred_at)"), :project_id)
        .pluck(Arel.sql("DATE(occurred_at)"), :project_id, Arel.sql("COUNT(*)"))

      projects_by_id = Project.where(id: rows.map { |r| r[1] }).index_by(&:id)
      rows.map do |day, project_id, count|
        project = projects_by_id[project_id]
        { date: day.to_date.iso8601, project_id: project_id, name: project&.name || "Unknown",
          slug: project&.slug, commit_count: count.to_i }
      end.sort_by { |row| [ row[:date], -row[:commit_count] ] }
    end

    # Window totals per user (for the Activity-tab table), sorted by count descending.
    def commits_by_user
      rows = base
        .where.not(user_id: nil)
        .group(:user_id)
        .pluck(:user_id, Arel.sql("COUNT(*)"), Arel.sql("MAX(occurred_at)"))

      users_by_id = User.where(id: rows.map(&:first)).index_by(&:id)
      mapped = rows.map do |user_id, count, last_at|
        user = users_by_id[user_id]
        { user_id: user_id, name: user&.name || "Unknown", email: user&.email,
          commit_count: count.to_i, last_commit_at: last_at&.iso8601 }
      end

      fold_non_contributors(
        mapped, sum_keys: %i[commit_count],
        overrides: { name: "Unattributed", email: nil, last_commit_at: nil }
      ).sort_by { |row| -row[:commit_count] }
    end

    # Window totals per project (for the Activity-tab table), sorted by count descending.
    def commits_by_project
      rows = base
        .where.not(project_id: nil)
        .group(:project_id)
        .pluck(:project_id, Arel.sql("COUNT(*)"), Arel.sql("MAX(occurred_at)"))

      projects_by_id = Project.where(id: rows.map(&:first)).index_by(&:id)
      rows.map do |project_id, count, last_at|
        project = projects_by_id[project_id]
        { project_id: project_id, name: project&.name || "Unknown", slug: project&.slug,
          commit_count: count.to_i, last_commit_at: last_at&.iso8601 }
      end.sort_by { |row| -row[:commit_count] }
    end

    # Commits whose author email did not match a member (user_id IS NULL). Kept as a named
    # count, not dropped — git_author_email stays recoverable in metadata.
    def unattributed_commits
      base.where(user_id: nil).count
    end

    # Commits not tied to a project (project_id IS NULL).
    def no_project_commits
      base.where(project_id: nil).count
    end

    # ---- Pull requests (event_type='review') ---------------------------------------------------

    # Window PR totals per member, sorted by count descending. Rows with user_id IS NULL are
    # excluded here and surfaced via #unattributed_prs (never dropped). "PR" == event_type='review'.
    def prs_by_user
      rows = review_base
        .where.not(user_id: nil)
        .group(:user_id)
        .pluck(:user_id, Arel.sql("COUNT(*)"), Arel.sql("MAX(occurred_at)"))

      users_by_id = User.where(id: rows.map(&:first)).index_by(&:id)
      rows.map do |user_id, count, last_at|
        user = users_by_id[user_id]
        { user_id: user_id, name: user&.name || "Unknown", email: user&.email,
          pr_count: count.to_i, last_pr_at: last_at&.iso8601 }
      end.sort_by { |row| -row[:pr_count] }
    end

    # Window PR totals per project, sorted by count descending. project_id IS NULL excluded here
    # and surfaced via #no_project_prs.
    def prs_by_project
      rows = review_base
        .where.not(project_id: nil)
        .group(:project_id)
        .pluck(:project_id, Arel.sql("COUNT(*)"), Arel.sql("MAX(occurred_at)"))

      projects_by_id = Project.where(id: rows.map(&:first)).index_by(&:id)
      rows.map do |project_id, count, last_at|
        project = projects_by_id[project_id]
        { project_id: project_id, name: project&.name || "Unknown", slug: project&.slug,
          pr_count: count.to_i, last_pr_at: last_at&.iso8601 }
      end.sort_by { |row| -row[:pr_count] }
    end

    # PRs whose author did not match a member (user_id IS NULL) — kept as a named count, not dropped.
    def unattributed_prs
      review_base.where(user_id: nil).count
    end

    # PRs not tied to a project (project_id IS NULL).
    def no_project_prs
      review_base.where(project_id: nil).count
    end

    # ---- Changed lines (summed from commit metadata) -------------------------------------------

    # Window line totals per member: { user_id, name, email, additions, deletions, changed_lines,
    # commit_count, partial }[]. Lines come from commit-event metadata; absent values count as 0 and
    # flip :partial via the lines_partial marker. user_id IS NULL excluded (see #unattributed_lines).
    def lines_by_user
      rows = base
        .where.not(user_id: nil)
        .group(:user_id)
        .pluck(:user_id,
               Arel.sql(line_sum_sql("additions")),
               Arel.sql(line_sum_sql("deletions")),
               Arel.sql("COUNT(*)"),
               Arel.sql(LINES_PARTIAL_SQL))

      users_by_id = User.where(id: rows.map(&:first)).index_by(&:id)
      mapped = rows.map do |user_id, additions, deletions, count, partial|
        user = users_by_id[user_id]
        line_row(additions, deletions,
                 user_id: user_id, name: user&.name || "Unknown", email: user&.email,
                 commit_count: count.to_i, partial: partial)
      end

      # AIX-861: project-scoped, non-contributor authors fold into one Unattributed row.
      fold_non_contributors(
        mapped, sum_keys: %i[additions deletions changed_lines commit_count],
        overrides: { name: "Unattributed", email: nil, partial: non_contributor_partial?(mapped) }
      ).sort_by { |row| -row[:changed_lines] }
    end

    # Window line totals per project: { project_id, name, slug, additions, deletions, changed_lines,
    # partial }[]. project_id IS NULL excluded (see #no_project_lines).
    def lines_by_project
      rows = base
        .where.not(project_id: nil)
        .group(:project_id)
        .pluck(:project_id,
               Arel.sql(line_sum_sql("additions")),
               Arel.sql(line_sum_sql("deletions")),
               Arel.sql(LINES_PARTIAL_SQL))

      projects_by_id = Project.where(id: rows.map(&:first)).index_by(&:id)
      rows.map do |project_id, additions, deletions, partial|
        project = projects_by_id[project_id]
        line_row(additions, deletions,
                 project_id: project_id, name: project&.name || "Unknown", slug: project&.slug,
                 partial: partial)
      end.sort_by { |row| -row[:changed_lines] }
    end

    # Line stats on commits whose author did not match a member (user_id IS NULL) — surfaced, not
    # dropped. { additions, deletions, changed_lines, partial }.
    def unattributed_lines
      line_totals(base.where(user_id: nil))
    end

    # Line stats on commits not tied to a project (project_id IS NULL).
    def no_project_lines
      line_totals(base.where(project_id: nil))
    end

    # ---- Features (ticket refs parsed from commit/PR metadata) ---------------------------------

    # Per-ticket-ref activity rollup for a single project, parsed from commit messages and PR
    # titles (Scm::FeatureRefExtractor). For each ref: commits, prs, changed_lines (+partial),
    # participants (exact, from SCM user_id). Activity only: no cost or spend is derived from
    # commits, PRs or lines here or anywhere downstream (AIX-781).
    #
    # @param project_id [String] required — features are a project drill-down
    # @param allowed_keys [Array<String>, nil] connector project keys to constrain refs, or nil
    def features_by_project(project_id, allowed_keys: nil)
      acc = Hash.new { |h, ref| h[ref] = new_feature_row(ref) }

      collect_feature_events(project_id, "commit", acc, allowed_keys)
      collect_feature_events(project_id, "review", acc, allowed_keys)

      rows = acc.values
      attach_participants!(rows)
      rows.sort_by { |r| [ -(r[:commits] + r[:prs]), -r[:changed_lines] ] }
    end

    private

    attr_reader :organization, :start_date, :end_date, :project_id, :user_id

    # Blank per-ref accumulator. :_user_activity tracks per-user commit/pr counts for participants
    # and is stripped before the row is returned.
    def new_feature_row(ref)
      { ref: ref, commits: 0, prs: 0, additions: 0, deletions: 0, changed_lines: 0,
        lines_partial: false, participants: [],
        _user_activity: Hash.new { |h, uid| h[uid] = { commits: 0, prs: 0 } } }
    end

    # Streams one event_type for a project, extracts refs from metadata, and folds each event into
    # every ref it mentions (a commit/PR touching N tickets counts toward all N). Plucked (not
    # find_each) — tool_events is a hypertable, and per-project SCM volume is small.
    def collect_feature_events(project_id, event_type, acc, allowed_keys)
      scoped(event_type: event_type)
        .where(project_id: project_id)
        .where.not(project_id: nil)
        .pluck(:user_id, :metadata)
        .each do |event_user_id, metadata|
          refs = Scm::FeatureRefExtractor.extract(metadata, allowed_keys: allowed_keys)
          next if refs.empty?

          refs.each { |ref| fold_event(acc[ref], event_user_id, metadata, event_type) }
        end
    end

    def fold_event(row, event_user_id, metadata, event_type)
      if event_type == "commit"
        row[:commits] += 1
        add, del = metadata_line_counts(metadata)
        row[:additions] += add
        row[:deletions] += del
        row[:changed_lines] += add + del
        row[:lines_partial] = true if metadata.is_a?(Hash) && metadata["lines_partial"]
        row[:_user_activity][event_user_id][:commits] += 1 if event_user_id
      else
        row[:prs] += 1
        row[:_user_activity][event_user_id][:prs] += 1 if event_user_id
      end
    end

    def metadata_line_counts(metadata)
      return [ 0, 0 ] unless metadata.is_a?(Hash)

      [ metadata["additions"].to_i, metadata["deletions"].to_i ]
    end

    # Resolves user_id → name once per call and materializes the participants list, sorted by
    # activity. Drops the internal :_user_activity bucket from each row.
    def attach_participants!(rows)
      user_ids = rows.flat_map { |r| r[:_user_activity].keys }.uniq
      names = User.where(id: user_ids).pluck(:id, :name).to_h

      rows.each do |row|
        row[:participants] = row.delete(:_user_activity).map do |uid, counts|
          { user_id: uid, name: names[uid] || "Unknown", commits: counts[:commits], prs: counts[:prs] }
        end.sort_by { |p| -(p[:commits] + p[:prs]) }
      end
    end

    # AIX-861: fold non-contributor authors of the scoped project into a
    # single Unattributed row. No-op for org-wide queries (project_id absent).
    def fold_non_contributors(rows, sum_keys:, overrides:)
      return rows if project_id.blank?

      Projects::UnattributedFolder.call(
        rows, contributor_ids,
        user_id_key: :user_id, sum_keys: sum_keys, unattributed_overrides: overrides
      )
    end

    # Per-day variant: fold non-contributors within each date bucket.
    def fold_per_day_non_contributors(rows)
      rows.group_by { |r| r[:date] }.flat_map do |date, day_rows|
        Projects::UnattributedFolder.call(
          day_rows, contributor_ids,
          user_id_key: :user_id, sum_keys: %i[commit_count],
          unattributed_overrides: { date: date, name: "Unattributed", email: nil }
        )
      end
    end

    # The folder only sums numeric keys, so the folded row's partial flag is OR-ed here.
    def non_contributor_partial?(rows)
      project_id.present? && rows.any? { |r| r[:partial] && !contributor_ids.include?(r[:user_id]) }
    end

    def contributor_ids
      @contributor_ids ||= begin
        project = Project.find_by(id: project_id)
        project ? Projects::ContributorUserIds.call(project) : Set.new
      end
    end

    def base
      scoped(event_type: "commit")
    end

    # PR/MR activity shares the commit scope but matches event_type='review' — the semantic the
    # GitLab/Bitbucket sync jobs (and ProjectFullSerializer) already use for pull/merge requests.
    # PR events always carry repository_id (Scm::PullRequestUpsert). Legacy raw webhook rows, written
    # before dedup, have none — they are excluded so one PR is never counted once per delivery.
    def review_base
      scoped(event_type: "review").where.not(repository_id: nil)
    end

    def scoped(event_type:)
      scope = organization.tool_events
        .where(event_type: event_type)
        .where(tool_name: known_tool_names)
        .where(occurred_at: start_date.beginning_of_day..end_date.end_of_day)
      scope = scope.where(project_id: project_id) if project_id.present?
      scope = scope.where(user_id: user_id) if user_id.present?
      scope
    end

    # SUM of a jsonb integer line field (additions/deletions), treating absent/NULL as 0 so that
    # budget-exhausted (lines_partial) commits contribute nothing rather than breaking the cast.
    def line_sum_sql(field)
      "COALESCE(SUM(COALESCE(NULLIF(metadata->>'#{field}', '')::int, 0)), 0)"
    end

    # TRUE if any grouped commit row was written without measured line stats (budget exhausted).
    LINES_PARTIAL_SQL = "BOOL_OR(COALESCE((metadata->>'lines_partial')::boolean, false))"

    # Builds a per-actor line row with additions/deletions and the derived changed_lines total.
    def line_row(additions, deletions, partial:, **identity)
      adds = additions.to_i
      dels = deletions.to_i
      identity.merge(additions: adds, deletions: dels, changed_lines: adds + dels,
                     partial: partial || false)
    end

    # Org-wide line totals over a commit scope (no grouping):
    # { additions, deletions, changed_lines, partial }. partial carries the same lower-bound marker
    # as the per-row rollups, so a bucket with budget-exhausted commits is never shown as exact.
    def line_totals(scope)
      adds, dels, partial = scope.pluck(Arel.sql(line_sum_sql("additions")), Arel.sql(line_sum_sql("deletions")),
                                        Arel.sql(LINES_PARTIAL_SQL)).first
      line_row(adds, dels, partial: partial)
    end

    # SCM tool names present in the live Postgres enum. Mirrors UsageAdapter's drift guard.
    def known_tool_names
      SCM_TOOL_NAMES & enum_tool_names
    end

    def enum_tool_names
      @enum_tool_names ||= ToolEvent.connection.select_values(<<~SQL)
        SELECT e.enumlabel
        FROM pg_enum e
        JOIN pg_type t ON t.oid = e.enumtypid
        WHERE t.typname = 'tool_name'
      SQL
    end
  end
end
