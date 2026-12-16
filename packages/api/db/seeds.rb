# This file contains seed data for development and testing
# Run with: rails db:seed

puts "Seeding database..."

# Controls whether the bulk simulation seed runs.
#   development: always runs (unconditional)
#   staging:     opt-in via RUN_HEAVY_SEED=1
#   production:  NEVER runs, even if RUN_HEAVY_SEED is set
def heavy_seed_enabled?
  return false if Rails.env.production?
  return true  if Rails.env.development?
  ENV["RUN_HEAVY_SEED"].present?
end

# SCHEMA INCOMPATIBILITY NOTE (AIX-363):
# This DB policy is served by InternalController#sanitization_policy as:
#   { data: { version, name, classification_rules, sanitization_rules } }
# but GetPolicyActivity falls back to DEFAULT_POLICY unless INTERNAL_API_KEY is set,
# AND SanitizationActivity iterates policy["rules"] (DEFAULT_POLICY shape) — not the
# classification_rules/sanitization_rules shape stored here. As long as INTERNAL_API_KEY
# is unset the DB policy is never consumed, so there is no live bug. However, if
# INTERNAL_API_KEY is ever configured, SanitizationActivity will receive the
# classification_rules/sanitization_rules shape and will silently skip all patterns
# (no "rules" key). A future story must either fix InternalController to re-map the DB
# policy to the DEFAULT_POLICY shape, or migrate the DB records to use the rules schema.
# Until then, keep this seed in sync with DEFAULT_POLICY patterns so the stored data
# remains the source of truth — even if its schema transformation is not yet wired up.
# Version 2 — bumped alongside DEFAULT_POLICY (AIX-363).
if SanitizationPolicy.count == 0
  puts "Creating default sanitization policy..."
  SanitizationPolicy.create!(
    version: 2,
    name: 'Default Policy',
    classification_rules: {
      patterns: [
        { name: 'api_key', regex: '(?i)(api[_-]?key|apikey)["\']?\s*[:=]\s*["\']?[a-zA-Z0-9_-]{20,}' },
        { name: 'anthropic_key', regex: 'sk-ant-[A-Za-z0-9_-]{20,}' },
        { name: 'openai_key', regex: 'sk-(proj-)?[A-Za-z0-9_-]{20,}' },
        { name: 'aws_key', regex: 'AKIA[0-9A-Z]{16}' },
        { name: 'aws_secret', regex: '(?<![A-Za-z0-9\/+=])[A-Za-z0-9\/+=]{40}(?![A-Za-z0-9\/+=])' },
        { name: 'github_token', regex: 'gh[pousr]_[A-Za-z0-9_]{20,}' },
        { name: 'slack_token', regex: 'xox[baprs]-[A-Za-z0-9-]{10,}' },
        { name: 'jwt', regex: 'eyJ[A-Za-z0-9_-]*\.eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]*' },
        { name: 'private_key', regex: '-----BEGIN (RSA |EC |DSA |OPENSSH )?PRIVATE KEY-----' },
        { name: 'email', regex: '[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}' },
        { name: 'phone', regex: '\+\d{1,3}[-.\s]?\d{2,4}[-.\s]?\d{2,4}[-.\s]?\d{2,6}\b' \
                                 '|\(\d{3}\)[-.\s]?\d{3}[-.]?\d{4}\b' \
                                 '|\b\d{3}[-.]?\d{3}[-.]?\d{4}\b' },
        { name: 'ssn', regex: '\b\d{3}-\d{2}-\d{4}\b' }
      ]
    },
    sanitization_rules: {
      actions: [
        { pattern: 'api_key', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'anthropic_key', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'openai_key', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'aws_key', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'aws_secret', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'github_token', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'slack_token', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'jwt', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'private_key', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'email', action: 'mask', mask_char: '*', visible_chars: 3 },
        { pattern: 'phone', action: 'redact', replacement: '[REDACTED]' },
        { pattern: 'ssn', action: 'redact', replacement: '[REDACTED]' }
      ]
    },
    is_active: true,
    effective_at: Time.current
  )
end

# Create known development users that should persist across reseeds
# These users authenticate via Keycloak and need to exist with their keycloak_sub
KNOWN_DEV_USERS = [
  {
    email: 'ada.lovelace@example.com',
    name: 'Ada Lovelace',
    keycloak_sub: 'ada.lovelace@example.com',
    global_admin: true,
    org_role: 'owner'
  },
  {
    email: 'alan.turing@example.com',
    name: 'Alan Turing',
    keycloak_sub: 'alan.turing@example.com',
    global_admin: true,
    org_role: 'owner'
  },
  {
    email: 'grace.hopper@example.com',
    name: 'Grace Hopper',
    keycloak_sub: 'grace.hopper@example.com',
    global_admin: true,
    org_role: 'owner'
  },
  {
    email: 'edsger.dijkstra@example.com',
    name: 'Edsger Dijkstra',
    keycloak_sub: 'edsger.dijkstra@example.com',
    global_admin: true,
    org_role: 'owner'
  },
  {
    email: 'linu.valds@example.com',
    name: 'Line Valds',
    keycloak_sub: 'linu.valds@example.com',
    global_admin: true,
    org_role: 'owner'
  }
].freeze

# Minimal seed: org + known team users + org settings.
# Runs on all non-production environments so staging team members can log in via Keycloak
# and the organization has working defaults — independent of heavy simulation data.
org = nil
unless Rails.env.production?
  org = Organization.find_or_create_by!(slug: 'dualboot-partners') do |o|
    o.name = 'Acme Corp'
  end
  puts "Organization: #{org.name}"

  puts "Creating known development users..."
  known_users = []
  KNOWN_DEV_USERS.each do |user_data|
    user = User.find_or_create_by!(email: user_data[:email]) do |u|
      u.keycloak_sub = user_data[:keycloak_sub]
      u.name = user_data[:name]
      u.global_admin = user_data[:global_admin] || false
    end

    # Update keycloak_sub if it changed (in case user logged in with different sub)
    user.update!(keycloak_sub: user_data[:keycloak_sub]) if user.keycloak_sub != user_data[:keycloak_sub]

    # Add to organization with specified role
    OrganizationMembership.find_or_create_by!(user: user, organization: org) do |m|
      m.role = user_data[:org_role] || 'member'
    end

    known_users << user
    puts "  Created/updated: #{user.email} (#{user_data[:org_role]})"
  end

  OrganizationSetting.set(org, 'alert_cost_daily', '500')
  OrganizationSetting.set(org, 'alert_cost_monthly', '5000')
  OrganizationSetting.set(org, 'alert_risk_critical', 'true')
  OrganizationSetting.set(org, 'alert_risk_high', 'true')
  OrganizationSetting.set(org, 'alert_usage_spike', 'true')
  OrganizationSetting.set(org, 'alert_email', 'true')
  OrganizationSetting.set(org, 'sanitize_api_keys', 'true')
  OrganizationSetting.set(org, 'sanitize_secrets', 'true')
  puts "Created organization settings"

  # FLOW-45 e2e fixtures (packages/web/e2e/member-profile-guard.spec.ts). Opt-in so staging
  # does not gain fake users: development always, other non-production envs with E2E_SEED=1.
  # Keycloak logins for these users come from keycloak/dev-e2e-users.sh (dev compose only).
  if Rails.env.development? || ENV["E2E_SEED"].present?
    e2e_user = lambda do |key, name|
      email = "e2e.#{key}@example.com"
      user = User.find_or_create_by!(email: email) do |u|
        u.keycloak_sub = email
        u.name = name
      end
      OrganizationMembership.find_or_create_by!(user: user, organization: org) { |m| m.role = "member" }
      user
    end
    e2e_po = e2e_user.call("po", "E2E Project Owner")
    e2e_pm = e2e_user.call("pm", "E2E Project Member")
    e2e_target = e2e_user.call("target", "E2E Target Member")

    # PO owns a project that contains the target; PM is only a plain member of another project.
    owned = Project.find_or_create_by!(organization: org, slug: "e2e-po-owned") { |p| p.name = "E2E PO Owned" }
    other = Project.find_or_create_by!(organization: org, slug: "e2e-pm-other") { |p| p.name = "E2E PM Other" }
    [
      [ e2e_po, owned, "owner" ],
      [ e2e_target, owned, "member" ],
      [ e2e_pm, other, "member" ]
    ].each do |user, project, role|
      ProjectMembership.find_or_create_by!(user: user, project: project) { |m| m.role = role }
    end
    puts "Created e2e role fixtures (PO, PM, target)"
  end
end

# Heavy simulation seed: 100 engineers, ~50k ToolEvents, 7 projects, GitHub connector.
# development: always runs | staging: set RUN_HEAVY_SEED=1 to opt in | production: never runs
if heavy_seed_enabled?
  puts "Seeding development data with realistic usage simulation..."
  puts "This simulates 100 engineers over 45 days"

  # Configuration for realistic seed
  NUM_ENGINEERS = 100
  NUM_DAYS = 45
  # Keep total events manageable (~50k max) while being realistic
  EVENTS_PER_ACTIVE_USER_PER_DAY = (5..30) # Range of events per active engineer per day
  ACTIVE_USER_PERCENTAGE = 0.7 # 70% of users are active on any given day
  WEEKEND_REDUCTION = 0.3 # 30% of weekday activity on weekends

  # Realistic first and last names for engineers
  first_names = %w[
    James John Robert Michael William David Richard Joseph Thomas Charles
    Christopher Daniel Matthew Anthony Mark Donald Steven Paul Andrew Joshua
    Mary Patricia Jennifer Linda Barbara Elizabeth Susan Jessica Sarah Karen
    Nancy Lisa Betty Margaret Sandra Ashley Kimberly Emily Donna Michelle
    Alex Jordan Taylor Morgan Casey Riley Quinn Blake Jamie Avery
  ]

  last_names = %w[
    Smith Johnson Williams Brown Jones Garcia Miller Davis Rodriguez Martinez
    Hernandez Lopez Gonzalez Wilson Anderson Thomas Taylor Moore Jackson Martin
    Lee Perez Thompson White Harris Sanchez Clark Ramirez Lewis Robinson
    Walker Young Allen King Wright Scott Torres Nguyen Hill Flores Green
    Adams Nelson Baker Hall Rivera Campbell Mitchell Carter Roberts
  ]

  # Tool configurations with realistic usage patterns
  # Valid tool_names: claude_code, cursor, windsurf, github_copilot, aider, continue, cody, tabnine, amazon_q, openrouter_api, anthropic_api, openai_api, gemini_api, custom
  # Valid event_types: chat, completion, edit, commit, review, test, debug, refactor, documentation, other
  TOOL_CONFIGS = {
    'github_copilot' => {
      weight: 0.40, # 40% of events
      event_types: %w[completion edit refactor],
      models: %w[gpt-4o gpt-4-turbo copilot-codex],
      avg_tokens_in: 150,
      avg_tokens_out: 100,
      avg_cost: 0.003
    },
    'cursor' => {
      weight: 0.30, # 30% of events
      event_types: %w[completion chat edit refactor debug],
      models: %w[claude-3-5-sonnet gpt-4o cursor-small],
      avg_tokens_in: 500,
      avg_tokens_out: 800,
      avg_cost: 0.012
    },
    'claude_code' => {
      weight: 0.15, # 15% of events
      event_types: %w[chat edit completion commit review test debug refactor],
      models: %w[claude-sonnet-4 claude-opus-4 claude-3-5-sonnet],
      avg_tokens_in: 2000,
      avg_tokens_out: 3000,
      avg_cost: 0.045
    },
    'windsurf' => {
      weight: 0.08, # 8% of events
      event_types: %w[chat completion edit],
      models: %w[claude-3-5-sonnet gpt-4o],
      avg_tokens_in: 600,
      avg_tokens_out: 900,
      avg_cost: 0.015
    },
    'cody' => {
      weight: 0.05, # 5% of events
      event_types: %w[chat completion documentation],
      models: %w[claude-3-5-sonnet gpt-4o],
      avg_tokens_in: 400,
      avg_tokens_out: 600,
      avg_cost: 0.01
    },
    'aider' => {
      weight: 0.02, # 2% of events
      event_types: %w[chat edit commit refactor],
      models: %w[claude-3-5-sonnet gpt-4o claude-opus-4],
      avg_tokens_in: 1500,
      avg_tokens_out: 2000,
      avg_cost: 0.035
    }
  }

  # Project templates
  PROJECT_TEMPLATES = [
    { name: 'Platform API', desc: 'Core backend API services', weight: 0.25 },
    { name: 'Web Dashboard', desc: 'React/Next.js frontend application', weight: 0.20 },
    { name: 'Mobile App', desc: 'React Native mobile application', weight: 0.15 },
    { name: 'Data Pipeline', desc: 'ETL and data processing services', weight: 0.15 },
    { name: 'ML Services', desc: 'Machine learning models and inference', weight: 0.10 },
    { name: 'DevOps', desc: 'Infrastructure and CI/CD automation', weight: 0.10 },
    { name: 'Documentation', desc: 'Technical docs and guides', weight: 0.05 }
  ]

  # Duration distribution (in milliseconds)
  DURATION_RANGES = {
    'fast' => (100..500),
    'medium' => (500..2000),
    'slow' => (2000..10000)
  }

  # Helper to select weighted random item
  def weighted_sample(items_with_weights)
    total = items_with_weights.values.sum
    r = rand * total
    items_with_weights.each do |item, weight|
      r -= weight
      return item if r <= 0
    end
    items_with_weights.keys.first
  end

  # Create 100 engineers
  puts "Creating #{NUM_ENGINEERS} engineers..."
  engineers = []

  NUM_ENGINEERS.times do |i|
    email = "engineer#{i + 1}@example.com"
    name = "#{first_names.sample} #{last_names.sample}"

    user = User.find_or_create_by!(email: email) do |u|
      u.keycloak_sub = "seed-user-#{SecureRandom.uuid}"
      u.name = name
      u.global_admin = (i == 0) # First user is admin
    end

    # Assign role based on position (post-AIX-201: admin removed as org role)
    role = case i
    when 0 then 'owner'
    when 1..4 then 'member'
    else 'member'
    end

    OrganizationMembership.find_or_create_by!(user: user, organization: org) do |m|
      m.role = role
    end

    engineers << user
  end
  puts "Created #{engineers.count} engineers"

  # Create projects
  puts "Creating projects..."
  projects = PROJECT_TEMPLATES.map do |template|
    slug = template[:name].downcase.gsub(/\s+/, '-')
    Project.find_or_create_by!(organization: org, slug: slug) do |p|
      p.name = template[:name]
      p.description = template[:desc]
    end
  end
  puts "Created #{projects.count} projects"

  # Assign engineers to projects (each engineer works on 2-4 projects)
  engineers.each do |engineer|
    num_projects = rand(2..4)
    engineer_projects = projects.sample(num_projects)

    engineer_projects.each_with_index do |project, idx|
      ProjectMembership.find_or_create_by!(user: engineer, project: project) do |m|
        m.role = idx == 0 ? 'member' : 'viewer'
      end
    end
  end
  puts "Assigned engineers to projects"

  # Create GitHub connector
  github_connector = OrganizationConnector.find_or_create_by!(
    organization: org,
    connector_type: 'github'
  ) do |c|
    c.access_token = 'DEVELOPMENT_PLACEHOLDER_NOT_A_REAL_TOKEN'
    c.is_active = true
    c.config = { organization: 'dualboot-partners' }
  end

  # Create repositories for projects
  projects.each_with_index do |project, idx|
    Repository.find_or_create_by!(
      project: project,
      organization_connector: github_connector,
      external_id: "repo-#{100000 + idx}"
    ) do |r|
      repo_name = project.slug
      r.name = repo_name
      r.full_name = "dualboot-partners/#{repo_name}"
      r.url = "https://github.com/dualboot-partners/#{repo_name}"
      r.default_branch = 'main'
    end
  end
  puts "Created repositories"

  # Generate tool events for the past NUM_DAYS days
  puts "Generating tool events for #{NUM_DAYS} days..."
  puts "This may take a moment..."

  total_events = 0
  tool_weights = TOOL_CONFIGS.transform_values { |c| c[:weight] }

  NUM_DAYS.times do |day_offset|
    date = day_offset.days.ago.to_date
    is_weekend = date.saturday? || date.sunday?
    activity_modifier = is_weekend ? WEEKEND_REDUCTION : 1.0

    # Determine active users for this day
    num_active = (NUM_ENGINEERS * ACTIVE_USER_PERCENTAGE * activity_modifier).round
    active_engineers = engineers.sample(num_active)

    active_engineers.each do |engineer|
      # Each active engineer generates some events
      num_events = rand(EVENTS_PER_ACTIVE_USER_PER_DAY) * activity_modifier
      num_events = num_events.round

      next if num_events == 0

      # Get engineer's projects
      engineer_projects = engineer.projects.to_a
      engineer_projects << nil # Allow some events without project

      num_events.times do
        tool_name = weighted_sample(tool_weights)
        config = TOOL_CONFIGS[tool_name]

        # Vary tokens with some randomness around the average
        tokens_in = (config[:avg_tokens_in] * rand(0.3..2.5)).round
        tokens_out = (config[:avg_tokens_out] * rand(0.3..2.5)).round
        cost = (config[:avg_cost] * rand(0.5..2.0)).round(6)

        duration_range = DURATION_RANGES.values.sample
        duration_ms = rand(duration_range)

        ToolEvent.create!(
          user: engineer,
          organization: org,
          project: engineer_projects.sample,
          tool_name: tool_name,
          event_type: config[:event_types].sample,
          model: config[:models].sample,
          tokens_in: tokens_in,
          tokens_out: tokens_out,
          cost_usd: cost,
          duration_ms: duration_ms,
          occurred_at: date.to_time + rand(8..20).hours + rand(0..3600).seconds,
          **ToolEvents::CanonicalColumns.for(ingest_channel: "package", user_id: engineer.id)
        )
        total_events += 1
      end
    end

    # Progress indicator
    if (day_offset + 1) % 10 == 0
      puts "  Processed #{day_offset + 1}/#{NUM_DAYS} days (#{total_events} events so far)"
    end
  end
  puts "Created #{total_events} tool events"

  # Create some user settings
  engineers.first(10).each do |engineer|
    UserSetting.set(engineer, 'theme', %w[dark light system].sample)
    UserSetting.set(engineer, 'notifications_enabled', 'true')
  end
  puts "Created user settings"

  # Calculate stats
  total_cost = ToolEvent.sum(:cost_usd)
  avg_daily_cost = total_cost / NUM_DAYS

  puts "\n" + "=" * 50
  puts "=== Realistic Seed Data Summary ==="
  puts "=" * 50
  puts "Users: #{User.count}"
  puts "Organizations: #{Organization.count}"
  puts "Organization Memberships: #{OrganizationMembership.count}"
  puts "Projects: #{Project.count}"
  puts "Project Memberships: #{ProjectMembership.count}"
  puts "Repositories: #{Repository.count}"
  puts "Tool Events: #{ToolEvent.count}"
  puts ""
  puts "=== Usage Statistics ==="
  puts "Days of data: #{NUM_DAYS}"
  puts "Total API Cost: $#{total_cost.round(2)}"
  puts "Avg Daily Cost: $#{avg_daily_cost.round(2)}"
  puts "Events by tool:"
  ToolEvent.group(:tool_name).count.each do |tool, count|
    pct = (count.to_f / ToolEvent.count * 100).round(1)
    puts "  #{tool}: #{count} (#{pct}%)"
  end
  puts ""
  puts "Model distribution:"
  ToolEvent.group(:model).count.sort_by { |_, count| -count }.first(10).each do |model, count|
    pct = (count.to_f / ToolEvent.count * 100).round(1)
    puts "  #{model}: #{count} (#{pct}%)"
  end
  puts "=" * 50
end

# Assign events to known dev users (these should have substantial data)
if org && KNOWN_DEV_USERS.any?
  puts "\nGenerating events for known development users..."

  KNOWN_DEV_USERS.each do |user_data|
    user = User.find_by(email: user_data[:email])
    next unless user

    # Assign this user to all projects as a member or admin
    org.projects.each do |project|
      ProjectMembership.find_or_create_by!(user: user, project: project) do |m|
        m.role = user_data[:org_role] == "owner" ? "owner" : "member"
      end
    end

    # Reassign 1500 random events to this user (more than default engineers)
    engineer_ids = User.where("email LIKE 'engineer%'").pluck(:id)
    events_to_reassign = ToolEvent.where(organization: org)
                                   .where(user_id: engineer_ids)
                                   .order(Arel.sql("RANDOM()"))
                                   .limit(1500)

    count = events_to_reassign.update_all(user_id: user.id)
    puts "  #{user.email}: assigned #{count} events, added to #{org.projects.count} projects"

    # Create some tool accounts for this user
    membership = user.organization_memberships.find_by(organization: org)
    if membership
      %w[claude_code cursor github_copilot].each do |tool|
        UserToolAccount.find_or_create_by!(
          organization_membership: membership,
          tool_name: tool
        ) do |ta|
          ta.external_user_id = "#{user.email.split('@').first}-#{tool}"
          ta.external_username = user.email.split('@').first
          ta.connection_state = "active"
        end
      end
      puts "  #{user.email}: created tool accounts"
    end
  end
end

# Also handle any other real users that might exist (logged in before reseed)
real_users = User.where("email LIKE '%example.com' AND email NOT LIKE 'engineer%@%'")
                 .where.not(email: KNOWN_DEV_USERS.map { |u| u[:email] })
                 .joins(:organization_memberships)
                 .where(organization_memberships: { organization_id: org&.id })
                 .distinct

if real_users.any?
  puts "\nAssigning events to #{real_users.count} other real user(s)..."
  real_users.each do |user|
    events_to_reassign = ToolEvent.where(organization: org)
                                   .where("user_id IN (?)", User.where("email LIKE 'engineer%'").pluck(:id))
                                   .order(Arel.sql("RANDOM()"))
                                   .limit(500)

    count = events_to_reassign.update_all(user_id: user.id)
    puts "  #{user.email}: assigned #{count} events"

    org&.projects&.limit(3)&.each do |project|
      ProjectMembership.find_or_create_by!(user: user, project: project) do |m|
        m.role = 'member'
      end
    end
  end
end

# Idempotent demo rows: user_id nil + correlation metadata for Unattributed Events UI / manual attribution QA
if heavy_seed_enabled? && org
  demo_tag = "unattributed_demo"
  unless ToolEvent.where(organization: org).where("metadata->>'seed_batch' = ?", demo_tag).exists?
    puts "\nCreating seed unattributed tool events (manual attribution demo, metadata.seed_batch=#{demo_tag})..."
    project = org.projects.first
    scenario_time = Time.current

    scenarios = [
      { tool_name: "cursor", event_type: "completion", model: "claude-3-5-sonnet",
        metadata: { "correlation_method" => "machine_id", "correlation_confidence" => 0.55, "seed_batch" => demo_tag } },
      { tool_name: "github_copilot", event_type: "completion", model: "gpt-4o",
        metadata: { "correlation_method" => "email", "correlation_confidence" => 0.62, "seed_batch" => demo_tag } },
      { tool_name: "claude_code", event_type: "chat", model: "claude-sonnet-4",
        metadata: { "correlation_method" => "tool_account", "correlation_confidence" => 0.68, "seed_batch" => demo_tag } },
      { tool_name: "windsurf", event_type: "edit", model: "gpt-4o",
        metadata: { "correlation_method" => "git_email", "correlation_confidence" => 0.48, "seed_batch" => demo_tag } },
      { tool_name: "cody", event_type: "chat", model: "claude-3-5-sonnet",
        metadata: { "correlation_method" => "ip_address", "correlation_confidence" => 0.35, "seed_batch" => demo_tag } },
      { tool_name: "cursor", event_type: "debug", model: "gpt-4o",
        metadata: { "correlation_method" => "direct_user_id", "correlation_confidence" => 0.45, "seed_batch" => demo_tag } },
      { tool_name: "aider", event_type: "commit", model: "claude-3-5-sonnet",
        metadata: { "seed_batch" => demo_tag } },
      { tool_name: "continue", event_type: "completion", model: "gpt-4o",
        metadata: { "seed_batch" => demo_tag } },
      { tool_name: "anthropic_api", event_type: "completion", model: "claude-opus-4",
        metadata: { "correlation_method" => "machine_id", "correlation_confidence" => 0.71, "seed_batch" => demo_tag } },
      { tool_name: "openai_api", event_type: "chat", model: "gpt-4o",
        metadata: { "correlation_method" => "email", "correlation_confidence" => 0.69, "seed_batch" => demo_tag } }
    ]

    scenarios.each_with_index do |row, i|
      ToolEvent.create!(
        user: nil,
        organization: org,
        project: project,
        tool_name: row[:tool_name],
        event_type: row[:event_type],
        model: row[:model],
        tokens_in: 400 + (i * 12),
        tokens_out: 180 + (i * 8),
        cost_usd: (0.003 + (i * 0.0007)).round(6),
        duration_ms: 600 + (i * 40),
        metadata: row[:metadata],
        occurred_at: scenario_time - (i * 90).minutes - i.hours,
        **ToolEvents::CanonicalColumns.for(ingest_channel: "package")
      )
    end
    puts "  Created #{scenarios.size} unattributed events for #{org.slug}"
  end
end

puts "Seeding complete!"
