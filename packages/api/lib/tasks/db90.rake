# frozen_string_literal: true

namespace :db90 do
  desc <<~DESC
    Backfill cost_usd for ToolEvents where tokens_in is present but cost_usd is nil.

    Calls ModelPricingService.calculate_cost for each qualifying event, sets cost_usd,
    and stamps metadata['cost_source'] = 'backfill'. Idempotent — skips events where
    cost_usd is already non-nil.

    Usage:
      rails db90:backfill_event_costs           # live run
      rails db90:backfill_event_costs[dry_run]  # report only, no writes
  DESC
  task :backfill_event_costs, [ :dry_run ] => :environment do |_t, args|
    dry_run = args[:dry_run].to_s.strip.downcase == "dry_run"

    scope = ToolEvent.where(cost_usd: nil).where.not(tokens_in: nil)
    total = scope.count

    puts "[db90:backfill_event_costs] #{dry_run ? '[DRY RUN] ' : ''}Starting backfill"
    puts "[db90:backfill_event_costs] Events to process: #{total}"
    puts "[db90:backfill_event_costs] Batch size: 500"
    puts ""

    processed = 0
    updated   = 0
    skipped   = 0
    errors    = 0

    scope.find_in_batches(batch_size: 500) do |batch|
      batch.each do |event|
        processed += 1

        result = ModelPricingService.calculate_cost(
          tokens_in:  event.tokens_in,
          tokens_out: event.tokens_out.to_i,
          model:      event.model,
          tool:       event.tool_name,
          organization: event.organization
        )
        total_cost = result[:total_cost]

        if total_cost.nil? || total_cost <= 0
          skipped += 1
          next
        end

        if dry_run
          puts "  [DRY RUN] id=#{event.id} tool=#{event.tool_name} model=#{event.model.inspect} " \
               "tokens_in=#{event.tokens_in} tokens_out=#{event.tokens_out} " \
               "→ cost_usd=#{total_cost}"
          updated += 1
        else
          new_metadata = (event.metadata || {}).merge("cost_source" => "backfill")
          event.update_columns(cost_usd: total_cost, cost_source: "server_estimated", metadata: new_metadata)
          updated += 1
        end
      rescue => e
        errors += 1
        warn "  [ERROR] id=#{event.id}: #{e.class}: #{e.message}"
      end

      puts "[db90:backfill_event_costs] Progress: #{processed}/#{total} processed, #{updated} #{dry_run ? 'would be ' : ''}updated, #{skipped} skipped, #{errors} errors"
    end

    puts ""
    puts "[db90:backfill_event_costs] Done."
    puts "  Total processed : #{processed}"
    puts "  #{dry_run ? 'Would update' : 'Updated'}      : #{updated}"
    puts "  Skipped         : #{skipped}"
    puts "  Errors          : #{errors}"

    exit 1 if errors > 0
  end

  # Slugs from db/seeds.rb PROJECT_TEMPLATES (name.parameterize-style: spaces → hyphens).
  DEMO_PROJECT_SLUGS = %w[
    platform-api web-dashboard mobile-app data-pipeline ml-services devops documentation
  ].freeze

  # Email LIKE pattern matching synthetic engineers created by db/seeds.rb.
  # Intentionally scoped to @example.com — stricter than the seed query
  # ("email LIKE 'engineer%'") to avoid matching engineer* accounts at other domains.
  SEED_USER_EMAIL_PATTERN = "engineer%@example.com"

  desc <<~DESC
    Delete demo projects seeded by PROJECT_TEMPLATES in db/seeds.rb for one organization.

    Does not touch projects created in the app unless their slug matches the demo list.
    Nullifies timeseries.tool_events.project_id / repository_id first (FK), then destroys the project.

    Usage (from packages/api):
      # zsh: quote the task or brackets are treated as globs — use quotes below.

      rails 'db90:cleanup_demo_projects[dry_run]'                         # list only
      rails db90:cleanup_demo_projects                                    # dualboot-partners, delete
      rails 'db90:cleanup_demo_projects[my-org-slug]'                     # delete for org slug
      rails 'db90:cleanup_demo_projects[my-org-slug,dry_run]'

    Allowed environments: development, staging (set ALLOW_PRODUCTION_CLEANUP=1 to override).
  DESC
  task :cleanup_demo_projects, [ :organization_slug, :dry_run ] => :environment do |_t, args|
    first = args[:organization_slug].to_s.strip
    second = args[:dry_run].to_s.strip

    dry_run = second.casecmp("dry_run").zero? || first.casecmp("dry_run").zero?

    unless Rails.env.development? || Rails.env.staging? || ENV["ALLOW_PRODUCTION_CLEANUP"].present?
      abort "[db90:cleanup_demo_projects] Refusing to run in #{Rails.env} " \
            "(set ALLOW_PRODUCTION_CLEANUP=1 only if you intend this)."
    end

    org_slug = first
    org_slug = "dualboot-partners" if org_slug.blank? || org_slug.casecmp("dry_run").zero?

    org = Organization.find_by(slug: org_slug)
    unless org
      abort "[db90:cleanup_demo_projects] Organization not found: slug=#{org_slug.inspect}"
    end

    projects = Project.where(organization: org, slug: DEMO_PROJECT_SLUGS).order(:slug)

    puts "[db90:cleanup_demo_projects] #{dry_run ? '[DRY RUN] ' : ''}org=#{org.slug} (#{org.name})"
    puts "[db90:cleanup_demo_projects] Demo slugs (from seeds PROJECT_TEMPLATES): #{DEMO_PROJECT_SLUGS.join(', ')}"
    puts "[db90:cleanup_demo_projects] Matching projects: #{projects.count}"
    projects.each { |p| puts "  - #{p.slug}  id=#{p.id}" }

    if projects.empty?
      puts "[db90:cleanup_demo_projects] Nothing to do."
      next
    end

    if dry_run
      puts "[db90:cleanup_demo_projects] DRY RUN — no rows deleted. Run without dry_run to destroy."
      next
    end

    projects.find_each do |project|
      ApplicationRecord.transaction do
        repo_ids = project.repositories.pluck(:id)
        ev_by_project = ToolEvent.where(project_id: project.id)
        n_proj = ev_by_project.update_all(project_id: nil, repository_id: nil)
        n_repo = repo_ids.empty? ? 0 : ToolEvent.where(repository_id: repo_ids).update_all(repository_id: nil)
        project.destroy!
        puts "[db90:cleanup_demo_projects] Destroyed #{project.slug} " \
             "(detached tool_events: by_project=#{n_proj}, by_repo=#{n_repo})"
      end
    end

    puts "[db90:cleanup_demo_projects] Done."
  end

  desc <<~DESC
    Delete unattributed demo tool events created by db/seeds.rb for one organization.

    Targets events where metadata->>'seed_batch' = 'unattributed_demo' (the 10 rows
    seeded for the manual-attribution QA demo).  Safe to run independently; also run
    this BEFORE db90:cleanup_demo_projects to avoid any dependency on which project
    those rows reference.

    Usage (from packages/api):
      rails 'db90:cleanup_demo_events[dry_run]'
      rails db90:cleanup_demo_events
      rails 'db90:cleanup_demo_events[my-org-slug]'
      rails 'db90:cleanup_demo_events[my-org-slug,dry_run]'

    Allowed environments: development, staging (set ALLOW_PRODUCTION_CLEANUP=1 to override).
  DESC
  task :cleanup_demo_events, [ :organization_slug, :dry_run ] => :environment do |_t, args|
    first  = args[:organization_slug].to_s.strip
    second = args[:dry_run].to_s.strip

    dry_run = second.casecmp("dry_run").zero? || first.casecmp("dry_run").zero?

    unless Rails.env.development? || Rails.env.staging? || ENV["ALLOW_PRODUCTION_CLEANUP"].present?
      abort "[db90:cleanup_demo_events] Refusing to run in #{Rails.env} " \
            "(set ALLOW_PRODUCTION_CLEANUP=1 only if you intend this)."
    end

    org_slug = first
    org_slug = "dualboot-partners" if org_slug.blank? || org_slug.casecmp("dry_run").zero?

    org = Organization.find_by(slug: org_slug)
    unless org
      abort "[db90:cleanup_demo_events] Organization not found: slug=#{org_slug.inspect}"
    end

    scope = ToolEvent.where(organization: org).where("metadata->>'seed_batch' = ?", "unattributed_demo")
    count = scope.count

    puts "[db90:cleanup_demo_events] #{dry_run ? '[DRY RUN] ' : ''}org=#{org.slug} (#{org.name})"
    puts "[db90:cleanup_demo_events] Events with seed_batch='unattributed_demo': #{count}"

    if count == 0
      puts "[db90:cleanup_demo_events] Nothing to do."
      next
    end

    if dry_run
      puts "[db90:cleanup_demo_events] DRY RUN — no rows deleted. Run without dry_run to destroy."
      next
    end

    deleted = scope.delete_all
    puts "[db90:cleanup_demo_events] Deleted #{deleted} demo event(s)."
    puts "[db90:cleanup_demo_events] Done."
  end

  desc <<~DESC
    Delete historical Claude Code local-command noise rows (zero tokens, no model).

    Targets tool_events where tool_name = 'claude_code', transcript_source = claude_jsonl,
    prompt_text matches local-command / command-name XML markers, and token totals are zero.
    Aligns with telemetry-mcp ingest filter (isClaudeNoiseTranscriptTurn).

    Usage (from packages/api):
      rails 'db90:cleanup_claude_noise_events[my-org-slug]'
      rails 'db90:cleanup_claude_noise_events[my-org-slug,dry_run]'

    After delete, MCP checkpoints in ~/.aixle-insights/state-*.json may still block re-send of
    valid turns for the same session; clear claude_code:{sessionId}:{turnIndex} keys only if
    you need to re-ingest legitimate turns (not required for noise cleanup).

    Allowed environments: development, staging (set ALLOW_PRODUCTION_CLEANUP=1 to override).
    On large orgs, run during off-peak hours — the DELETE scans all historical partitions.
  DESC
  task :cleanup_claude_noise_events, [ :organization_slug, :dry_run ] => :environment do |_t, args|
    first  = args[:organization_slug].to_s.strip
    second = args[:dry_run].to_s.strip

    dry_run = second.casecmp("dry_run").zero? || first.casecmp("dry_run").zero?

    unless Rails.env.development? || Rails.env.staging? || ENV["ALLOW_PRODUCTION_CLEANUP"].present?
      abort "[db90:cleanup_claude_noise_events] Refusing to run in #{Rails.env} " \
            "(set ALLOW_PRODUCTION_CLEANUP=1 only if you intend this)."
    end

    org_slug = first.casecmp("dry_run").zero? ? "" : first
    if org_slug.blank?
      abort "[db90:cleanup_claude_noise_events] Usage: " \
            "rails 'db90:cleanup_claude_noise_events[ORG_SLUG]' or " \
            "rails 'db90:cleanup_claude_noise_events[ORG_SLUG,dry_run]'"
    end

    org = Organization.find_by(slug: org_slug)
    unless org
      abort "[db90:cleanup_claude_noise_events] Organization not found: slug=#{org_slug.inspect}"
    end

    noise_prompt_sql = <<~SQL.squish.freeze
      (
        metadata->>'prompt_text' ILIKE '%<local-command-caveat%'
        OR metadata->>'prompt_text' ILIKE '%<local-command-stdout%'
        OR metadata->>'prompt_text' ILIKE '%<command-name>%'
      )
    SQL

    scope = ToolEvent.where(organization: org)
      .where(tool_name: "claude_code")
      .where("metadata->>'transcript_source' = ?", "claude_jsonl")
      .where(model: nil)
      .where(tokens_in: [ nil, 0 ])
      .where(tokens_out: [ nil, 0 ])
      .where(noise_prompt_sql)

    count = scope.count

    puts "[db90:cleanup_claude_noise_events] #{dry_run ? '[DRY RUN] ' : ''}org=#{org.slug} (#{org.name})"
    puts "[db90:cleanup_claude_noise_events] Matching noise events: #{count}"

    if count.zero?
      puts "[db90:cleanup_claude_noise_events] Nothing to do."
      next
    end

    unique_sessions = scope.distinct.count(Arel.sql("metadata->>'session_id'"))
    puts "[db90:cleanup_claude_noise_events] Matching events span #{unique_sessions} session(s)"

    if dry_run
      puts "[db90:cleanup_claude_noise_events] DRY RUN — no rows deleted. Run without dry_run to destroy."
      next
    end

    deleted = scope.delete_all
    puts "[db90:cleanup_claude_noise_events] Deleted #{deleted} noise event(s)."
    puts "[db90:cleanup_claude_noise_events] Done."
  end

  desc <<~DESC
    Delete synthetic engineer* users seeded by db/seeds.rb for one organization.

    Matches users whose email matches '#{SEED_USER_EMAIL_PATTERN}'.
    NOTE: the email match is global — organization_slug is used only for dry-run
    reporting context and does not limit which user records are removed.

    Deletion order (FK-safe):
      1. ToolEvents          — delete_all (restrict_with_error on User)
      2. AdminAuditLogs      — delete_all (restrict_with_error on User)
      3. ProjectAuditLogs    — update_all(actor_id: nil)
      4. OrganizationAuditLogs — update_all(actor_id: nil)
      5. Issues              — update_all(assignee_id: nil)
      6. OrganizationRetentionPolicies — update_all(updated_by_id: nil)
      7. ProjectRetentionPolicies      — update_all(updated_by_id: nil)
      8. User.destroy_all    — cascades memberships, tool accounts, settings, invitations

    Remaining synthetic data: db/seeds.rb reassigns ~1500 events per real dev user
    (KNOWN_DEV_USERS) via update_all(user_id: real_user.id).  Those events now sit on
    real user IDs and are NOT removed by this task.  Real dev accounts will still show
    synthetic usage history after cleanup.

    Usage (from packages/api):
      rails 'db90:cleanup_seed_users[dry_run]'
      rails db90:cleanup_seed_users
      rails 'db90:cleanup_seed_users[my-org-slug]'
      rails 'db90:cleanup_seed_users[my-org-slug,dry_run]'

    Allowed environments: development, staging (set ALLOW_PRODUCTION_CLEANUP=1 to override).
  DESC
  task :cleanup_seed_users, [ :organization_slug, :dry_run ] => :environment do |_t, args|
    first  = args[:organization_slug].to_s.strip
    second = args[:dry_run].to_s.strip

    dry_run = second.casecmp("dry_run").zero? || first.casecmp("dry_run").zero?

    unless Rails.env.development? || Rails.env.staging? || ENV["ALLOW_PRODUCTION_CLEANUP"].present?
      abort "[db90:cleanup_seed_users] Refusing to run in #{Rails.env} " \
            "(set ALLOW_PRODUCTION_CLEANUP=1 only if you intend this)."
    end

    org_slug = first
    org_slug = "dualboot-partners" if org_slug.blank? || org_slug.casecmp("dry_run").zero?

    org = Organization.find_by(slug: org_slug)
    unless org
      abort "[db90:cleanup_seed_users] Organization not found: slug=#{org_slug.inspect}"
    end

    seed_users = User.where("email LIKE ?", SEED_USER_EMAIL_PATTERN)
    seed_user_ids = seed_users.pluck(:id)

    puts "[db90:cleanup_seed_users] #{dry_run ? '[DRY RUN] ' : ''}org=#{org.slug} (#{org.name})"
    puts "[db90:cleanup_seed_users] Email pattern: #{SEED_USER_EMAIL_PATTERN}"
    puts "[db90:cleanup_seed_users] Matching users: #{seed_user_ids.size}"

    if seed_user_ids.empty?
      puts "[db90:cleanup_seed_users] Nothing to do."
      next
    end

    tool_events_count       = ToolEvent.where(user_id: seed_user_ids).count
    admin_audit_logs_count  = AdminAuditLog.where(admin_user_id: seed_user_ids).count
    project_audit_logs_count = ProjectAuditLog.where(actor_id: seed_user_ids).count
    org_audit_logs_count    = OrganizationAuditLog.where(actor_id: seed_user_ids).count
    issues_count            = Issue.where(assignee_id: seed_user_ids).count
    org_retention_count     = OrganizationRetentionPolicy.where(updated_by_id: seed_user_ids).count
    proj_retention_count    = ProjectRetentionPolicy.where(updated_by_id: seed_user_ids).count

    puts "[db90:cleanup_seed_users]   tool_events to delete:              #{tool_events_count}"
    puts "[db90:cleanup_seed_users]   admin_audit_logs to delete:         #{admin_audit_logs_count}"
    puts "[db90:cleanup_seed_users]   project_audit_logs to nullify:      #{project_audit_logs_count}"
    puts "[db90:cleanup_seed_users]   organization_audit_logs to nullify: #{org_audit_logs_count}"
    puts "[db90:cleanup_seed_users]   issues to nullify:                  #{issues_count}"
    puts "[db90:cleanup_seed_users]   org_retention_policies to nullify:  #{org_retention_count}"
    puts "[db90:cleanup_seed_users]   proj_retention_policies to nullify: #{proj_retention_count}"

    if dry_run
      puts "[db90:cleanup_seed_users] DRY RUN — no rows deleted. Run without dry_run to destroy."
      next
    end

    ApplicationRecord.transaction do
      ToolEvent.where(user_id: seed_user_ids).delete_all
      AdminAuditLog.where(admin_user_id: seed_user_ids).delete_all
      ProjectAuditLog.where(actor_id: seed_user_ids).update_all(actor_id: nil)
      OrganizationAuditLog.where(actor_id: seed_user_ids).update_all(actor_id: nil)
      Issue.where(assignee_id: seed_user_ids).update_all(assignee_id: nil)
      OrganizationRetentionPolicy.where(updated_by_id: seed_user_ids).update_all(updated_by_id: nil)
      ProjectRetentionPolicy.where(updated_by_id: seed_user_ids).update_all(updated_by_id: nil)

      destroyed = User.where(id: seed_user_ids).destroy_all
      puts "[db90:cleanup_seed_users] Destroyed #{destroyed.size} seed user(s)."
    end

    puts "[db90:cleanup_seed_users] Done."
  end

  desc <<~DESC
    Delete ALL tool events for one organization. Use to wipe synthetic/seed usage data
    from staging when events have been reassigned to real user accounts and cannot be
    identified by metadata alone.

    This is destructive and irreversible — any real usage captured for the org is also
    removed. Intended for staging/development environments only.

    Usage (from packages/api):
      rails 'db90:wipe_org_events[dry_run]'
      rails db90:wipe_org_events
      rails 'db90:wipe_org_events[my-org-slug]'
      rails 'db90:wipe_org_events[my-org-slug,dry_run]'

    Allowed environments: development, staging (set ALLOW_PRODUCTION_CLEANUP=1 to override).
  DESC
  task :wipe_org_events, [ :organization_slug, :dry_run ] => :environment do |_t, args|
    first  = args[:organization_slug].to_s.strip
    second = args[:dry_run].to_s.strip

    dry_run = second.casecmp("dry_run").zero? || first.casecmp("dry_run").zero?

    unless Rails.env.development? || Rails.env.staging? || ENV["ALLOW_PRODUCTION_CLEANUP"].present?
      abort "[db90:wipe_org_events] Refusing to run in #{Rails.env} " \
            "(set ALLOW_PRODUCTION_CLEANUP=1 only if you intend this)."
    end

    org_slug = first
    org_slug = "dualboot-partners" if org_slug.blank? || org_slug.casecmp("dry_run").zero?

    org = Organization.find_by(slug: org_slug)
    unless org
      abort "[db90:wipe_org_events] Organization not found: slug=#{org_slug.inspect}"
    end

    count = ToolEvent.where(organization: org).count

    puts "[db90:wipe_org_events] #{dry_run ? '[DRY RUN] ' : ''}org=#{org.slug} (#{org.name})"
    puts "[db90:wipe_org_events] Tool events to delete: #{count}"

    if count == 0
      puts "[db90:wipe_org_events] Nothing to do."
      next
    end

    if dry_run
      puts "[db90:wipe_org_events] DRY RUN — no rows deleted. Run without dry_run to destroy."
      next
    end

    deleted = ToolEvent.where(organization: org).delete_all
    puts "[db90:wipe_org_events] Deleted #{deleted} tool event(s)."
    puts "[db90:wipe_org_events] Done."
  end

  desc <<~DESC
    Backfill project_id on historical timeseries.tool_events where it is safe to infer the
    project from organization-scoped project membership.

    Rules (conservative):
      - Only users who belong to exactly ONE project in the organization (via project_memberships)
        get their NULL project_id events updated for that org.
      - Users with multiple projects in the org: no UPDATE; their NULL project_id rows stay NULL.
      - Events with user_id NULL are never updated (no membership key).

    Idempotent: each UPDATE only touches rows with project_id IS NULL, so re-runs skip already
    attributed events.

    Writes are batched: each iteration selects up to 1000 row ids still having project_id NULL,
    then issues UPDATE ... WHERE id IN (...) AND project_id IS NULL to reduce lock duration on
    the Timescale hypertable.

    Timescale / performance: those id plucks use org + user + NULL project_id without a time
    predicate unless BACKFILL_FROM is set, so PostgreSQL may scan (and decompress) many chunks for
    users with long history. Monitor hypertable chunk decompression and I/O during the run.

    Optional ENV["BACKFILL_FROM"]: an ISO8601 (or other Time.zone.parse-able) lower bound; when set,
    only rows with occurred_at >= that instant are counted and updated (narrows chunk scans; opt-in
    for throughput, not required for correctness). Invalid values are logged and ignored.

    Usage (from packages/api):
      rails db90:backfill_project_attribution
      rails db90:backfill_project_attribution[dry_run]  # report only, no writes
      BACKFILL_FROM=2024-01-01T00:00:00Z rails db90:backfill_project_attribution

    Dry-run is only via the [dry_run] rake argument above; ENV["DRY_RUN"] is not read.
  DESC
  task :backfill_project_attribution, [ :dry_run ] => :environment do |_t, args|
    dry_run = args[:dry_run].to_s.strip.downcase == "dry_run"

    puts "[db90:backfill_project_attribution] #{dry_run ? '[DRY RUN] ' : ''}Starting backfill"

    stats = Backfills::ProjectAttributionBackfill.run(dry_run: dry_run)

    if dry_run
      puts "[db90:backfill_project_attribution] Summary: organizations_scanned=#{stats[:organizations_scanned]} " \
           "would_update_events=#{stats[:would_update_events]}"
    else
      puts "[db90:backfill_project_attribution] Summary: organizations_scanned=#{stats[:organizations_scanned]} " \
           "events_updated=#{stats[:events_updated]}"
    end
    puts "[db90:backfill_project_attribution] Done."
  end

  desc <<~DESC
    Reproject billing_line_items (usage / seat) for a historical window.

    Runs Billing::LineItemProjector across the requested date range for one org (by slug)
    or all orgs. Idempotent — safe to re-run; matching rows are updated in place via the
    billing_line_items idempotency key, never duplicated.

    Usage (from packages/api):
      rails db90:backfill_billing_line_items                       # all orgs, last 90 days
      rails 'db90:backfill_billing_line_items[my-org-slug]'        # one org, last 90 days
      rails 'db90:backfill_billing_line_items[my-org-slug,180]'    # one org, last 180 days
      rails 'db90:backfill_billing_line_items[,180]'               # all orgs, last 180 days
  DESC
  task :backfill_billing_line_items, [ :organization_slug, :lookback_days ] => :environment do |_t, args|
    org_slug = args[:organization_slug].to_s.strip
    lookback_days = (args[:lookback_days].presence || 90).to_i

    end_date = Date.current
    start_date = end_date - lookback_days

    organizations =
      if org_slug.present?
        org = Organization.find_by(slug: org_slug)
        abort "[db90:backfill_billing_line_items] Organization not found: slug=#{org_slug.inspect}" unless org
        [ org ]
      else
        Organization.all
      end

    puts "[db90:backfill_billing_line_items] Window: #{start_date}..#{end_date} (#{lookback_days} days)"

    total = 0
    organizations.each do |org|
      written = Billing::LineItemProjector.call(organization: org, start_date: start_date, end_date: end_date)
      total += written
      puts "[db90:backfill_billing_line_items]   org=#{org.slug} rows=#{written}"
    end

    puts "[db90:backfill_billing_line_items] Done. Total rows written: #{total}"
  end

  # Staging data for card #43 (US 24 / A1: invoice replaces connector seat rows). Test-marked,
  # card-namespaced and removable: org slug CARD43_SLUG, invoices with message_id prefix
  # CARD43_PREFIX, connector-style rows stamped metadata.fixture = "card43".
  CARD43_SLUG = "card43-us24-test"
  CARD43_PREFIX = "card43-us24-"

  desc <<~DESC
    Seed card #43 (US 24) staging data: org #{CARD43_SLUG} with connector seat rows and parsed
    invoices for the current month (invoice wins), the previous month (invoice only wins there),
    and two months back (held, unvouched invoice -> connector stays), plus a cursor pool row.
    Idempotent. The owner must already exist (log in once with that email).

    Usage (from packages/api):
      rails "db90:seed_card43_us24[owner@example.com]"
  DESC
  task :seed_card43_us24, [ :owner_email ] => :environment do |_t, args|
    owner = User.find_by("lower(email) = ?", args[:owner_email].to_s.strip.downcase)
    abort "[db90:seed_card43_us24] owner_email must be an existing user" if owner.nil?

    org = Organization.find_or_create_by!(slug: CARD43_SLUG) { |o| o.name = "Card 43 US24 test" }
    OrganizationMembership.find_or_create_by!(organization: org, user: owner) { |m| m.role = "owner" }

    month = Date.current.beginning_of_month
    connector_row = lambda do |provider, model, cost, start|
      row = BillingLineItem.find_or_initialize_by(
        organization: org, provider: provider, billing_model: model, period_start: start
      )
      row.update!(period_grain: "cycle", period_end: start.end_of_month, cost_usd: cost, cost_source: "billed",
                  metadata: { "source" => "connector_config", "fixture" => "card43" })
    end
    invoice = lambda do |key, start, amount, trust: "verified"|
      inv = ProviderInvoice.find_or_initialize_by(organization: org, message_id: "#{CARD43_PREFIX}#{key}")
      inv.update!(provider: "anthropic", received_at: (start + 1).to_time, raw_status: "received", source: "inbound",
                  trust: trust, parse_status: "parsed", invoice_number: "CARD43-#{key}", vendor_account_id: "CARD43",
                  currency: "USD", total: amount,
                  parsed_lines: [ { "kind" => "subscription", "amount" => amount, "description" => "Team seats" } ])
    end

    connector_row.call("anthropic", "seat", 300, month)
    connector_row.call("anthropic", "seat", 150, month - 1.month)
    connector_row.call("anthropic", "seat", 100, month - 2.months)
    connector_row.call("cursor", "pool", 75, month)
    invoice.call("current", month, 375)
    invoice.call("previous", month - 1.month, 200)
    invoice.call("held", month - 2.months, 120, trust: "forwarded")

    Billing::LineItemProjector.call(organization: org, start_date: month - 3.months, end_date: Date.current)
    puts "[db90:seed_card43_us24] seeded org #{CARD43_SLUG} (#{org.id}); " \
         "#{BillingLineItem.where(organization: org).count} line items"
  end

  desc "Remove everything seed_card43_us24 created (org #{CARD43_SLUG} and its rows). Idempotent."
  task cleanup_card43_us24: :environment do
    org = Organization.find_by(slug: CARD43_SLUG)
    if org.nil?
      puts "[db90:cleanup_card43_us24] nothing to remove"
      next
    end

    BillingLineItem.where(organization: org).delete_all
    ProviderInvoice.where(organization: org).where("message_id LIKE ?", "#{CARD43_PREFIX}%").destroy_all
    org.destroy!
    puts "[db90:cleanup_card43_us24] removed org #{CARD43_SLUG}"
  end
end
