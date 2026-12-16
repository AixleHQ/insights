# frozen_string_literal: true

class AiUsageSyncJob
  include Sidekiq::Job

  sidekiq_options queue: "ai", retry: 3

  SUPPORTED_PROVIDERS = %w[openrouter anthropic openai gemini].freeze

  # OpenRouter Activity API only retains the last 30 completed UTC days.
  # Use 29 days to stay safely within that window.
  OPENROUTER_INITIAL_SYNC_DAYS = 29
  OPENROUTER_RECURRING_SYNC_DAYS = 7

  ANTHROPIC_INITIAL_SYNC_DAYS = 90
  ANTHROPIC_RECURRING_SYNC_DAYS = 7

  OPENAI_INITIAL_SYNC_DAYS = 90
  OPENAI_RECURRING_SYNC_DAYS = 7

  INITIAL_SYNC_DAYS = {
    "openrouter" => OPENROUTER_INITIAL_SYNC_DAYS,
    "anthropic" => ANTHROPIC_INITIAL_SYNC_DAYS,
    "openai" => OPENAI_INITIAL_SYNC_DAYS
  }.freeze

  OPENROUTER_MGMT_KEY_ERROR_FRAGMENT = "Only management keys can fetch activity for an account"
  OPENROUTER_DATE_RANGE_ERROR_FRAGMENT = "Date must be within the last 30"

  INCOMPLETE_SYNC_ERROR = "Usage sync did not complete. Try syncing again."

  # project_connector_id narrows the run to one project connector (manual project sync).
  def perform(organization_id = nil, provider = nil, project_connector_id = nil)
    Rails.logger.info("[AiUsageSyncJob] Starting AI usage reconciliation...")

    stats = { organizations_processed: 0, events_reconciled: 0, errors: [] }

    organizations = if organization_id
                      Organization.where(id: organization_id)
    else
                      Organization.all
    end

    organizations.find_each do |org|
      begin
        @initial_backfill_days = 0
        reconciled = reconcile_organization(org, provider, project_connector_id)
        stats[:organizations_processed] += 1
        stats[:events_reconciled] += reconciled
        enqueue_billing_projection(org)
      rescue => e
        stats[:errors] << { organization_id: org.id, error: e.message }
        Rails.logger.error("[AiUsageSyncJob] Error reconciling org #{org.slug}: #{e.message}")
      end
    end

    release_unfinished_project_connector(project_connector_id) if project_connector_id

    Rails.logger.info("[AiUsageSyncJob] Completed. Processed: #{stats[:organizations_processed]}, Reconciled: #{stats[:events_reconciled]}, Errors: #{stats[:errors].size}")
    stats
  end

  private

  # A manual project sync parks the connector in `testing`. If the run failed before reaching
  # it (the org-level rescue above swallows the error), nothing else would ever move it on and
  # the UI would show a sync in progress forever.
  def release_unfinished_project_connector(project_connector_id)
    connector = ProjectConnector.find_by(id: project_connector_id)
    connector.mark_error!(INCOMPLETE_SYNC_ERROR) if connector&.status == "testing"
  end

  def reconcile_organization(org, provider_filter = nil, project_connector_id = nil)
    total_reconciled = 0

    providers = provider_filter ? [ provider_filter ] : SUPPORTED_PROVIDERS

    providers.each do |provider|
      connectors_to_sync(org, provider, project_connector_id).each do |connector|
        reconciled = reconcile_provider(org, connector, provider)
        total_reconciled += reconciled
      end
    end

    total_reconciled
  end

  # Project-level AI connectors (AIX-885) carry their own provider key and are polled
  # alongside the org's connectors; their events are attributed to the owning project.
  def connectors_to_sync(org, provider, project_connector_id)
    project_connectors = ProjectConnector.joins(:project)
      .where(projects: { organization_id: org.id }, connector_type: provider, is_active: true)
    return project_connectors.where(id: project_connector_id).to_a if project_connector_id

    org.organization_connectors.where(connector_type: provider, is_active: true).to_a + project_connectors.to_a
  end

  def project_connector?(connector)
    connector.is_a?(ProjectConnector)
  end

  # An initial sync backfills up to INITIAL_SYNC_DAYS of usage, but the default projection
  # only reprojects 35 days, so the older part never reached billing_line_items (AIX-886).
  # Project the whole backfill instead — not debounced, since a debounced default-window run
  # already holding the key would swallow it.
  def enqueue_billing_projection(org)
    if @initial_backfill_days > BillingProjectionJob::DEFAULT_LOOKBACK_DAYS
      BillingProjectionJob.perform_async(org.id, @initial_backfill_days)
    else
      BillingProjectionJob.enqueue_debounced(org.id)
    end
  end

  # Syncs one provider for one connector; returns the count of tool events reconciled
  # (0 on skip/empty/handled failure), which bubbles up to perform's events_reconciled.
  def reconcile_provider(org, connector, provider)
    sync_started_at = Time.current
    initial_sync = connector.last_sync_at.nil?
    no_events = 0

    # :skip = provider not polled (event-driven like OpenRouter); clear a manual-sync `testing`
    # back to `connected` (not last_sync_at — webhook owns it) or it wedges on "Syncing"
    # (AIX-793). nil = fetch failed — surface as error so it doesn't sit on stale "syncing".
    usage_data = fetch_provider_usage(connector, provider, org)
    if usage_data == :skip
      connector.mark_connected! if connector.status == "testing"
      return no_events
    end

    if usage_data.nil?
      connector.mark_error!("#{provider} usage sync failed — provider returned no data", sync_started_at: sync_started_at)
      Rails.logger.warn("[AiUsageSyncJob] #{provider} fetch failed for org #{org.slug} — marked connector errored")
      return no_events
    end

    # empty array means no new data — still mark synced.
    if usage_data.empty?
      connector.mark_synced!(sync_started_at: sync_started_at)
      return no_events
    end

    reconciled = if provider == "openrouter"
      batch_upsert_openrouter_usage(org, connector, usage_data)
    else
      upsert_usage_one_by_one(org, connector, provider, usage_data)
    end
    attribute_synced_usage(org, provider, usage_data)

    connector.mark_synced!(sync_started_at: sync_started_at)
    @initial_backfill_days = [ @initial_backfill_days, INITIAL_SYNC_DAYS.fetch(provider, 0) ].max if initial_sync
    reconciled
  rescue Oauth::PermissionDeniedError => e
    Rails.logger.warn("[AiUsageSyncJob] OpenAI permission denied for org #{org.slug} — #{e.message}")
    no_events
  rescue Oauth::ConnectorAuthError => e
    # 401/403 — dead key, deterministic and non-retryable. Mark errored and return (no re-raise)
    # so it doesn't drive the retry schedule into Rollbar (AIX-858).
    connector.mark_error!(e.message, sync_started_at: sync_started_at,
                          error_kind: OrganizationConnector::ERROR_KIND_AUTH_REVOKED)
    Rails.logger.warn("[AiUsageSyncJob] #{provider} auth rejected for org #{org.slug} — #{e.message}")
    no_events
  rescue StandardError => e
    error_message = normalize_sync_error(provider, e.message)
    connector.mark_error!(error_message, sync_started_at: sync_started_at)
    Rails.logger.warn("[AiUsageSyncJob] Failed to reconcile #{provider} for org #{org.slug}: #{error_message}")
    no_events
  end

  # Bulk upsert for OpenRouter daily-aggregate events.
  #
  # Uses BatchConnectorUpsert (3 SQL statements regardless of batch size) instead of
  # the N×1 loop used for other providers. A lazy backfill step seeds
  # connector_event_dedup from pre-existing tool_events so that events created before
  # this path was introduced are not duplicated on the first batch run.
  def batch_upsert_openrouter_usage(org, connector, usage_data)
    backfill_openrouter_dedup(org, connector, usage_data)

    records = usage_data.map do |usage|
      tool_event_attributes_for_usage(usage, connector).merge(
        unique_value: dedup_unique_value(usage[:external_id], connector),
        organization_id: org.id,
        tool_name: "openrouter_api"
      )
    end

    ActiveRecord::Base.transaction do
      ToolEvents::BatchConnectorUpsert.call(unique_key: "external_id", records:, ingest_channel: "provider_sync")
      reap_legacy_openrouter_aggregates(org, connector, usage_data)
    end
    records.size
  end

  # One-time transition cleanup (AIX-830). Per-key activity (metadata.openrouter_api_key_hash
  # present) supersedes the old date/model aggregate for the same day, so the legacy aggregate
  # (no api_key_hash, different external_id) would double count. Only the portion that per-key
  # rows now cover is removed: legacy cost/tokens are reduced by the per-key totals for the same
  # date and model, and a row is deleted only when fully covered. Spend from deleted or unlisted
  # keys stays as a remainder on the legacy row, flagged so a later run never subtracts the same
  # per-key rows twice. Runs inside the upsert's transaction.
  def reap_legacy_openrouter_aggregates(org, connector, usage_data)
    per_key = usage_data.select do |u|
      u.dig(:metadata, :openrouter_api_key_hash).present? && u.dig(:metadata, :usage_date).present?
    end
    return if per_key.empty?

    covered = per_key.each_with_object(Hash.new { |h, k| h[k] = { cost: 0.to_d } }) do |u, acc|
      acc[[ u.dig(:metadata, :usage_date).to_s, u[:model].to_s ]][:cost] += u[:cost_usd].to_d
    end

    legacy = org.tool_events
      .where(tool_name: "openrouter_api")
      .where("metadata->>'connector_id' = ?", connector.id.to_s)
      .where("metadata->>'usage_date' IN (?)", covered.keys.map(&:first).uniq)
      .where(user_id: nil)
      .where.not(Arel.sql("metadata ? 'openrouter_api_key_hash'"))
      .where.not(Arel.sql("metadata ? 'legacy_remainder'"))
      .order(:id)

    deleted = 0
    legacy.group_by { |e| [ e.metadata["usage_date"].to_s, e.model.to_s ] }.each do |key, events|
      remaining = covered[key]
      next unless remaining

      events.each do |event|
        cost = event.cost_usd.to_d
        take = [ cost, remaining[:cost] ].min
        remaining[:cost] -= take
        left = cost - take

        if left <= 0
          ToolEvent.where(id: event.id).delete_all
          deleted += 1
        elsif take.positive?
          ratio = left / cost
          ToolEvent.where(id: event.id).update_all(
            cost_usd: left,
            tokens_in: (event.tokens_in.to_i * ratio).round,
            tokens_out: (event.tokens_out.to_i * ratio).round,
            metadata: event.metadata.merge("legacy_remainder" => true)
          )
        end
      end
    end

    Rails.logger.info("[AiUsageSyncJob] Reaped #{deleted} legacy OpenRouter aggregate events for org #{org.slug}") if deleted.positive?
  end

  # Seeds connector_event_dedup for any openrouter_api tool_events that were created
  # by the old per-row path and are not yet tracked in the dedup table.
  # Runs once per batch; subsequent runs are cheap because all rows already exist.
  def backfill_openrouter_dedup(org, connector, usage_data)
    external_ids = usage_data.map { |u| u[:external_id].to_s }
    return if external_ids.empty?
    dedup_values = external_ids.map { |external_id| dedup_unique_value(external_id, connector) }

    already_tracked = ConnectorEventDedup
      .where(
        organization_id: org.id,
        tool_name: "openrouter_api",
        event_type: "completion",
        unique_key: "external_id",
        unique_value: dedup_values
      )
      .pluck(:unique_value)
      .to_set

    untracked_ids = external_ids.reject do |external_id|
      already_tracked.include?(dedup_unique_value(external_id, connector))
    end
    return if untracked_ids.empty?

    existing_events = org.tool_events
      .where(tool_name: "openrouter_api")
      .where("metadata->>'connector_id' = ?", connector.id.to_s)
      .where("metadata->>'external_id' IN (?)", untracked_ids)
      .pluck(Arel.sql("metadata->>'external_id'"), :id)

    # Legacy fallback: events created before connector-scoped metadata did not store
    # connector_id. Only safe when one active openrouter connector exists in the org.
    # Project connectors are newer than that format, so legacy rows are never theirs.
    if existing_events.empty? && !project_connector?(connector) &&
        org.organization_connectors.where(connector_type: "openrouter", is_active: true).count == 1
      existing_events = org.tool_events
        .where(tool_name: "openrouter_api")
        .where("metadata->>'connector_id' IS NULL")
        .where("metadata->>'external_id' IN (?)", untracked_ids)
        .pluck(Arel.sql("metadata->>'external_id'"), :id)
    end

    return if existing_events.empty?

    now = Time.current
    dedup_rows = existing_events.map do |external_id, event_id|
      {
        organization_id: org.id,
        tool_name: "openrouter_api",
        event_type: "completion",
        unique_key: "external_id",
        unique_value: dedup_unique_value(external_id, connector),
        tool_event_id: event_id,
        updated_at: now
      }
    end

    upsert_dedup_rows(dedup_rows)
  end

  def upsert_usage_one_by_one(org, connector, provider, usage_data)
    reconciled = 0
    single_connector = !project_connector?(connector) &&
      org.organization_connectors.where(connector_type: provider, is_active: true).count == 1
    usage_data.each do |usage|
      event = find_matching_event(org, connector, provider, usage, single_connector:)

      if event
        attributes = tool_event_attributes_for_usage(usage, connector)
        metadata = event.metadata.is_a?(Hash) ? event.metadata.deep_stringify_keys : {}
        next_metadata = metadata.merge(attributes.delete(:metadata))

        if sync_update_needed?(event, attributes, next_metadata)
          event.update!(attributes.merge(metadata: next_metadata))
          reconciled += 1
        end
      else
        create_event_from_usage(org, connector, provider, usage)
        reconciled += 1
      end
    end
    reconciled
  end

  # Billing events carry the owner only as metadata (email / external_user_id); the
  # CorrelationService turns that into user_id. The AttributionJob cron only looks back
  # LOOKBACK (7 days), but an initial sync backfills up to 90 days, so anything older than a
  # week would stay Unattributed forever (AIX-830 reopen). Attribute the synced window here.
  def attribute_synced_usage(org, provider, usage_data)
    earliest = usage_data.filter_map { |usage| usage[:occurred_at] }.min
    return unless earliest

    Ai::CorrelationService.correlate_unattributed(
      organization: org,
      tool_name: "#{provider}_api",
      since: (earliest.to_date - 1).beginning_of_day,
      min_confidence: OrganizationSetting.get(org, "min_attribution_confidence", default: AttributionJob::MIN_CONFIDENCE).to_f
    )
  rescue StandardError => e
    # The usage itself is synced; a failed attribution pass must not flip the connector to error.
    Rails.logger.warn("[AiUsageSyncJob] Attribution of synced #{provider} usage failed for org #{org.slug}: #{e.message}")
  end

  def fetch_provider_usage(connector, provider, org)
    case provider
    when "openrouter"
      # org not passed — OpenRouter returns pre-billed costs; pricing overrides don't apply
      fetch_openrouter_usage(connector)
    when "anthropic"
      fetch_anthropic_usage(connector, org)
    when "openai"
      fetch_openai_usage(connector, org)
    when "gemini"
      fetch_gemini_usage(connector)
    else
      :skip
    end
  end

  def fetch_gemini_usage(connector)
    provider = Oauth::GeminiProvider.new(connector)
    data = provider.fetch_usage
    return [] if data.nil?
    data
  end

  def fetch_openrouter_usage(connector)
    # When the OpenRouter Broadcast Webhook is active, per-request ToolEvents
    # are created in real time by OpenrouterTraceJob. Skip Activity API polling
    # to avoid creating duplicate daily-aggregate events alongside the per-request ones.
    if connector.webhook_active?
      Rails.logger.info("[AiUsageSyncJob] Skipping OpenRouter Activity poll for org #{connector.organization.slug} — webhook active")
      return :skip
    end

    days_back = connector.last_sync_at ? OPENROUTER_RECURRING_SYNC_DAYS : OPENROUTER_INITIAL_SYNC_DAYS
    provider = Oauth::OpenrouterProvider.new(connector)
    provider.fetch_activity(start_date: days_back.days.ago.to_date, end_date: Date.yesterday)
  end

  def fetch_anthropic_usage(connector, organization)
    # Requires an Admin API key (sk-ant-admin...) stored in connector.access_token
    days_back = connector.last_sync_at ? ANTHROPIC_RECURRING_SYNC_DAYS : ANTHROPIC_INITIAL_SYNC_DAYS
    provider = Oauth::AnthropicProvider.new(connector)
    data = provider.fetch_usage(start_date: days_back.days.ago.to_date, end_date: Date.today)
    return nil unless data

    # Billing usage is grouped by api_key_id and carries no email/owner, so a one-shot
    # api_key_id -> owner email map (AIX-828) lets the CorrelationService email step
    # attribute the member. Fetched once per sync; {} when the Admin key lacks the scope.
    key_emails = provider.api_key_email_map

    data.map do |entry|
      cost = ModelPricingService.calculate_cost(
        tokens_in: entry[:tokens_in],
        tokens_out: entry[:tokens_out],
        cache_read_tokens: entry[:cache_read_tokens].to_i,
        cache_write_tokens: entry[:cache_write_tokens].to_i,
        model: entry[:model],
        organization: organization
      )
      metadata = (entry[:metadata] || {}).merge(
        cache_read_tokens: entry[:cache_read_tokens].to_i,
        cache_write_tokens: entry[:cache_write_tokens].to_i,
        **anthropic_attribution_metadata(entry[:api_key_id], key_emails[entry[:api_key_id]])
      )
      entry.merge(cost_usd: cost[:total_cost], metadata: metadata)
    end
  end

  # Anthropic's api_key_id is external (not our FK). When the owner email resolves (AIX-828),
  # we stamp metadata.email so CorrelationService binds the member — the key id is NEVER a user
  # id. When it can't resolve, we ride the id as external_user_id so a manual
  # UserToolAccount(anthropic_api, <id>) can still bind; absent that, the row stays pooled.
  def anthropic_attribution_metadata(api_key_id, owner_email = nil)
    return {} if api_key_id.blank?

    metadata = { anthropic_api_key_id: api_key_id }
    if owner_email.present?
      metadata[:email] = owner_email
    else
      metadata[:external_user_id] = api_key_id
    end
    metadata
  end

  def fetch_openai_usage(connector, organization)
    days_back  = connector.last_sync_at ? OPENAI_RECURRING_SYNC_DAYS : OPENAI_INITIAL_SYNC_DAYS
    date_range = { start_date: days_back.days.ago.to_date, end_date: Date.today }

    provider = Oauth::OpenaiProvider.new(connector)
    data = provider.fetch_usage(**date_range)
    return nil unless data
    return [] if data.empty?

    # PermissionDeniedError from fetch_costs propagates to reconcile_provider (warns + skips).
    # Non-permission failures are rescued inside fetch_costs (returns partial hash);
    # entries without a match fall back to ModelPricingService.
    costs = provider.fetch_costs(**date_range)

    data.map do |entry|
      model             = entry[:model]
      date              = entry[:occurred_at].to_date
      openai_user_id    = entry[:openai_user_id]
      openai_project_id = entry[:openai_project_id]
      api_cost          = costs[[ model, openai_user_id, openai_project_id, date ]]

      cost_usd =
        if !api_cost.nil?
          api_cost
        else
          ModelPricingService.calculate_cost(
            tokens_in:    entry[:tokens_in],
            tokens_out:   entry[:tokens_out],
            cache_read_tokens: entry[:cache_read_tokens] || 0,
            model:        model,
            organization: organization
          )[:total_cost]
        end

      entry.merge(
        cost_usd: cost_usd,
        project_id: Billing::OpenaiProjectResolver.call(organization: organization, openai_project_id: openai_project_id),
        metadata: openai_attribution_metadata(openai_user_id, openai_project_id)
      )
    end
  end

  # OpenAI ids are external (not our FKs): user id rides as external_user_id so CorrelationService
  # binds it via UserToolAccount(openai_api, <id>); project id rides as openai_project_id for
  # audit even after the sync resolves it to our project_id via ProjectSetting.
  def openai_attribution_metadata(openai_user_id, openai_project_id)
    metadata = {}
    metadata["external_user_id"] = openai_user_id if openai_user_id.present?
    metadata["openai_project_id"] = openai_project_id if openai_project_id.present?
    metadata
  end

  def find_matching_event(org, connector, provider, usage, single_connector: nil)
    scope = org.tool_events.where(tool_name: "#{provider}_api")

    all_ids = ([ usage[:external_id] ] + Array(usage[:legacy_external_ids])).map(&:to_s)
    id_scope = scope.where("metadata->>'external_id' IN (?)", all_ids)

    single_connector = org.organization_connectors.where(connector_type: provider, is_active: true).count == 1 if single_connector.nil?

    # Dedup on the provider-stable external_id, not our connector.id: reconnect destroys the
    # connector row and mints a new UUID, so connector-scoped matching re-inserted identical
    # rows on every reconnect (AIX-842).
    return id_scope.order(created_at: :asc).first if single_connector

    # Multiple connectors of the same provider = distinct accounts with non-colliding
    # external_ids; prefer this connector's row, then the legacy connector_id-less one.
    id_scope.where("metadata->>'connector_id' = ?", connector.id.to_s).order(created_at: :asc).first ||
      id_scope.where("metadata->>'connector_id' IS NULL").order(created_at: :asc).first
  end

  def create_event_from_usage(org, connector, provider, usage)
    attributes = tool_event_attributes_for_usage(usage, connector).merge(
      organization_id: org.id,
      tool_name: "#{provider}_api"
    )
    ToolEvent.create!(ToolEvents::CanonicalColumns.stamp(attributes, ingest_channel: "provider_sync"))
  end

  def tool_event_attributes_for_usage(usage, connector)
    metadata = {
      external_id: usage[:external_id],
      connector_id: connector.id,
      reconciled: true
    }.merge(usage[:metadata] || {})

    attributes = {
      event_type: "completion",
      model: usage[:model],
      tokens_in: usage[:tokens_in],
      tokens_out: usage[:tokens_out],
      cost_usd: usage[:cost_usd],
      occurred_at: usage[:occurred_at],
      metadata: metadata
    }
    # Only set project_id when the provider resolved one (e.g. OpenAI project mapping). Never
    # write nil over an already-attributed event on re-sync — attribution jobs may have set it.
    # A project connector's key belongs to its project, which wins over any provider mapping.
    project_id = project_connector?(connector) ? connector.project_id : usage[:project_id]
    attributes[:project_id] = project_id if project_id.present?
    attributes.merge!(usage.slice(:cache_read_tokens, :cache_write_tokens))
  end

  def sync_update_needed?(event, attributes, metadata)
    comparable_metadata = event.metadata.is_a?(Hash) ? event.metadata.deep_stringify_keys : {}

    event.model != attributes[:model] ||
      event.tokens_in != attributes[:tokens_in] ||
      event.tokens_out != attributes[:tokens_out] ||
      event.cache_read_tokens != (attributes[:cache_read_tokens] || 0) ||
      event.cache_write_tokens != (attributes[:cache_write_tokens] || 0) ||
      event.cost_usd.to_f != attributes[:cost_usd].to_f ||
      (attributes.key?(:project_id) && event.project_id != attributes[:project_id]) ||
      event.occurred_at != attributes[:occurred_at] ||
      comparable_metadata != metadata.deep_stringify_keys
  end

  def normalize_sync_error(provider, error_message)
    return error_message unless provider == "openrouter"

    if error_message.include?(OPENROUTER_MGMT_KEY_ERROR_FRAGMENT)
      "OpenRouter usage sync requires a management key. Reconnect this integration with a management key to fetch activity data."
    elsif error_message.include?(OPENROUTER_DATE_RANGE_ERROR_FRAGMENT)
      "OpenRouter Activity API only provides data for the last 30 days. Sync window has been adjusted automatically — please retry."
    else
      error_message
    end
  end

  # Mirrors BatchConnectorUpsert#bulk_upsert_dedup_rows — raw SQL required
  # because Rails upsert_all sets id = NULL on bigserial columns (Rails 8.1 bug),
  # triggering NOT NULL violation.
  def upsert_dedup_rows(rows)
    return if rows.empty?

    conn = ConnectorEventDedup.connection
    table = ConnectorEventDedup.quoted_table_name
    conflict_cols = %w[organization_id tool_name event_type unique_key unique_value]
                      .map { |c| conn.quote_column_name(c) }.join(", ")
    col_names = rows.first.keys.map { |k| conn.quote_column_name(k) }.join(", ")

    values_sql = rows.map do |row|
      vals = row.values.map { |v| v.nil? ? "NULL" : conn.quote(v) }
      "(#{vals.join(', ')})"
    end.join(", ")

    sql_template = "INSERT INTO %s (%s) VALUES %s ON CONFLICT (%s) DO UPDATE SET tool_event_id = EXCLUDED.tool_event_id, updated_at = EXCLUDED.updated_at"
    conn.execute(format(sql_template, table, col_names, values_sql, conflict_cols))
  end

  # OpenRouter external_ids (date:endpoint:model) carry no account, so a project connector's
  # rows are namespaced by connector to keep them from merging into the org connector's rows.
  # Org connectors keep the bare id so existing dedup rows still match.
  def dedup_unique_value(external_id, connector)
    project_connector?(connector) ? "#{connector.id}:#{external_id}" : external_id.to_s
  end
end
