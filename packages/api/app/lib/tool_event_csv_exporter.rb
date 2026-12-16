# frozen_string_literal: true

# Generates a role-scoped CSV from a ToolEvent relation.
# Pure Ruby module — no Rails controller dependency.
#
# Roles:
#   :member      — base columns only; no user data
#   :org_admin   — adds user_email
#   :global_admin — adds user_email, model, session_id (from metadata)
module ToolEventCsvExporter
  MEMBER_HEADERS = %w[
    occurred_at tool_name event_type risk_level
    project tokens_in tokens_out cost_usd
  ].freeze

  ORG_ADMIN_HEADERS    = (MEMBER_HEADERS + %w[user_email]).freeze
  GLOBAL_ADMIN_HEADERS = (ORG_ADMIN_HEADERS + %w[model session_id]).freeze

  SUMMARY_PARAM_KEYS = %w[
    tool_name event_type user_id project_id repository_id model start_date end_date risk_level search
  ].freeze

  # Builds rows for the CSV preamble: title "Applied filters", then one row per active filter.
  # @param filter_params [Hash] string/symbol keys from permitted export params
  # @param organization [Organization, nil] used to resolve project name
  # @return [Array<String>, nil] nil when no filter keys are present
  def self.filter_summary_lines_for_export(filter_params, organization: nil)
    fp = filter_params.transform_keys(&:to_s).slice(*SUMMARY_PARAM_KEYS)
    lines = []

    lines << "Tool: #{fp['tool_name']}"                       if fp["tool_name"].present?
    lines << "Event type: #{fp['event_type']}"                if fp["event_type"].present?
    lines << "Model: #{fp['model']}"                          if fp["model"].present?
    lines << "From: #{fp['start_date']}"                      if fp["start_date"].present?
    lines << "To: #{fp['end_date']}"                          if fp["end_date"].present?
    lines << "Risk level: #{fp['risk_level']}"                if fp["risk_level"].present?
    lines << "Search: #{fp['search']}"                        if fp["search"].present?

    if fp["user_id"].present?
      email = User.find_by(id: fp["user_id"])&.email
      lines << "User: #{email || fp['user_id']}"
    end

    if fp["project_id"].present?
      project_label =
        if organization
          organization.projects.find_by(id: fp["project_id"])&.name || fp["project_id"]
        else
          fp["project_id"]
        end
      lines << "Project: #{project_label}"
    end

    if (repository_label = repository_summary_label(fp["repository_id"], organization))
      lines << "Repository: #{repository_label}"
    end

    return nil if lines.empty?

    [ "Applied filters", *lines ]
  end

  # "No repository" for the none sentinel, full_name for known repositories (raw id when
  # not found in the org or no org given). Malformed tokens are not printed.
  def self.repository_summary_label(value, organization)
    tokens = Array.wrap(value).flatten.flat_map { |v| v.to_s.split(",") }.map(&:strip).reject(&:empty?)
    uuids = tokens.grep(ToolEventFilterable::UUID_RE)
    names = organization ? Repository.where(organization_id: organization.id, id: uuids).pluck(:id, :full_name).to_h : {}

    labels = tokens.filter_map do |token|
      if token == ToolEventFilterable::TOOL_EVENT_NO_REPOSITORY then "No repository"
      elsif token.match?(ToolEventFilterable::UUID_RE) then names[token.downcase] || token
      end
    end
    labels.uniq.join(", ").presence
  end

  BATCH_SIZE = 1_000

  # Yields events in the relation's order without loading (or preloading associations for)
  # the whole result set at once. Preloading a 100k+ event relation builds one giant
  # `IN (<all ids>)` query per association, which can exhaust Postgres memory
  # (AIX-777). We fetch the ordered ids once, then load small batches by id and keep
  # the original ORDER BY (find_each/in_batches would override it with primary-key order).
  # Non-relation enumerables (arrays in specs) are iterated as is.
  def self.each_event(events, batch_size: BATCH_SIZE, &block)
    return events.each(&block) unless events.is_a?(ActiveRecord::Relation)

    includes = events.includes_values
    events.except(:includes, :preload, :eager_load).pluck(:id).each_slice(batch_size) do |ids|
      batch = events.klass.where(id: ids)
      batch = batch.includes(*includes) if includes.any?
      by_id = batch.index_by(&:id)
      ids.each { |id| block.call(by_id[id]) if by_id.key?(id) }
    end
  end

  # @param filter_summary_lines [Array<String>, nil] optional preamble before column headers (see {#filter_summary_lines_for_export})
  def self.generate(events, role, filter_summary_lines: nil)
    headers =
      case role
      when :global_admin then GLOBAL_ADMIN_HEADERS
      when :org_admin    then ORG_ADMIN_HEADERS
      else                    MEMBER_HEADERS
      end

    require "csv"
    CSV.generate(headers: true) do |csv|
      if filter_summary_lines.present?
        filter_summary_lines.each { |line| csv << [ line ] }
        csv << []
      end
      csv << headers
      each_event(events) do |event|
        row = [
          event.occurred_at&.iso8601,
          event.tool_name,
          event.event_type,
          risk_level_for(event),
          event.project&.name,
          event.tokens_in,
          event.tokens_out,
          event.cost_usd
        ]
        row << event.user&.email                  if role.in?(%i[org_admin global_admin])
        row << csv_safe(event.model)               if role == :global_admin
        row << event.metadata&.dig("session_id")  if role == :global_admin
        csv << row
      end
    end
  end

  def self.risk_level_for(event)
    event.canonical_risk_level
  end

  # Neutralises CSV formula-injection for values that may contain arbitrary
  # strings (e.g. model column) from legacy/pre-normalisation rows.
  # Prefixes cells starting with a formula trigger (= + @ or a leading tab)
  # with a single quote so spreadsheet applications treat them as literals.
  # NOTE: "-" is intentionally NOT guarded — it is not a formula trigger in
  # Excel/Sheets and prefixing it would corrupt legitimate names like
  # "-preview-model" for any consumer that re-imports the export.
  def self.csv_safe(value)
    return value if value.nil?

    str = value.to_s
    str.start_with?("=", "+", "@", "\t") ? "'#{str}" : str
  end
end
