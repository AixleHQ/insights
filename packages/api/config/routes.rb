require "sidekiq/web"
require_relative "../lib/admin_constraint"

Rails.application.routes.draw do
  # Dev-only mail preview. Deliberately NOT under /admin — that path implies
  # admin authentication, which this engine doesn't have.
  if Rails.env.development?
    mount LetterOpenerWeb::Engine, at: "/letter_opener"
  end

  # Health check endpoint
  get "health", to: "health#show"
  get "health/db", to: "health#db"
  get "up" => "rails/health#show", as: :rails_health_check

  direct :login do |options = {}|
    redirect = options[:redirect]
    redirect.present? ? "/login?#{{ redirect: redirect }.to_query}" : "/login"
  end

  # API routes
  namespace :api do
    # Internal API for Temporal workers and other internal services
    scope :internal, controller: "internal" do
      post "tool_events", action: :create_tool_event
      post "audit_logs", action: :create_audit_log
      post "alerts", action: :create_alert
      post "broadcasts", action: :create_broadcast
      post "event_texts", action: :create_event_text
      get "organizations/:id/sanitization_policy", action: :sanitization_policy
    end

    namespace :v1 do
      # User routes
      get "users/me", to: "users#me"
      patch "users/me", to: "users#update"
      get "users/me/organizations", to: "users#organizations"
      patch "users/me/organizations/welcome", to: "users#acknowledge_all_organization_welcomes"
      patch "users/me/organizations/:id/welcome", to: "users#acknowledge_organization_welcome"
      get "users/me/favorites", to: "users#favorites"
      get "users/me/settings", to: "users#settings"
      get "users/me/tool_accounts", to: "users#tool_accounts"
      get "users/me/tool_status", to: "users#tool_status"
      put "users/me/settings/:key", to: "users#update_setting"
      delete "users/me/settings/:key", to: "users#destroy_setting"
      get   "users/me/personal_settings", to: "user_personal_settings#show"
      patch "users/me/personal_settings", to: "user_personal_settings#update"
      post "users/me/stop_impersonation", to: "users#stop_impersonation"
      resource :avatar, only: [ :create, :destroy ], controller: "user_avatars", path: "users/me/avatar"
      get "users/me/exports", to: "user_exports#show"

      post "aixle_flow/pairing_codes", to: "aixle_flow_pairing_codes#create"

      # Organization routes
      resources :organizations do
        member do
          get :retention_policy
          patch :retention_policy, action: :update_retention_policy
          get :retention_preview
          get :settings
          put "settings/:key", action: :update_setting
          delete "settings/:key", action: :destroy_setting
          get :model_pricing, to: "model_pricing#index"
        end

        # Pricing overrides (CRUD)
        resources :model_pricing_overrides,
          path: "model_pricing/overrides",
          only: %i[index create update destroy]

        # Organization members
        resources :members, controller: "organization_members" do
          member do
            get :stats
            get :events
            get :dashboard_stats
            get :cost_profile
            get :connected_principals
            get :prompt_insights
            get :removal_preview
            get "stats/heatmap", action: :member_heatmap
            get "stats/daily_by_tool", action: :member_daily_by_tool
            get "stats/daily_by_model", action: :member_daily_by_model
          end
        end

        # Organization invitations
        resources :invitations do
          member do
            post :resend
          end
        end

        # Notification routing configuration
        resources :notification_routes, only: %i[index create update destroy]

        # Scheduled report exports
        resources :scheduled_exports, only: %i[index create update destroy]

        # On-demand export records (history + async generation)
        resources :export_records, only: %i[index create]

        # Organization audit logs (export + unified must precede the resource to avoid capture by :index)
        get "audit_logs/unified/export", to: "unified_audit_logs#export"
        get "audit_logs/unified",        to: "unified_audit_logs#index"
        resources :audit_logs, controller: "organization_audit_logs", only: [ :index ]

        # Retention purge logs (compliance evidence)
        resources :retention_logs, controller: "retention_purge_logs", only: [ :index ]

        # Webhook delivery history and retry
        resources :webhook_deliveries, only: [ :index ] do
          member do
            post :retry, action: :retry_action
          end
        end

        # Organization connectors
        resources :connectors, controller: "organization_connectors" do
          member do
            post :test
            post :sync
            post :regenerate_token
            get  :ingest_token
            get  :available_repos
            get  :available_projects
            get  :sync_status
            post :send_test
            get  :inbox_status
            post :disable
            post :enable
          end
          collection do
            get :health
            get "authorize/:type", action: :authorize_url
            post :callback
          end
        end

        # Ingested provider invoices + data-source traceability (AIX-821).
        resources :invoices, only: %i[index show], controller: "provider_invoices" do
          collection do
            get :seat_timeline
            get :summary
          end
          member do
            get :original
            get "attachments/:index", action: :attachment
            patch :verify
          end
        end

        # Org-level provider enable/disable settings (Admin manage catalog)
        resources :organization_provider_settings, only: [ :index, :update ], param: :provider

        # User tool accounts (scoped to current user's membership)
        resources :tool_accounts, controller: "user_tool_accounts" do
          member do
            post :regenerate_token
          end
        end

        # Organization projects
        resources :projects, only: [ :index, :create ]

        # Events
        resources :events, only: [ :index, :show ] do
          collection do
            get  :summary
            get  :unattributed
            get  :export
            post :attribute_bulk
            get  :unmapped_actors
            post :map_actor
            get  :attribution_status
            post :run_attribution
          end
          member do
            get  :audit_trail
            post :attribute
          end
        end

        # Async export job status (> 100k row exports)
        resources :event_export_jobs, only: [ :show ] do
          member do
            get :download
          end
        end

        # Telemetry ingestion
        post "telemetry/ingest", to: "telemetry#ingest"
        post "telemetry/batch", to: "telemetry#batch"

        # Aggregated report exports
        get "reports/export", to: "reports#export"

        # Stats
        get "stats/overview", to: "stats#overview"
        get "stats/active_users", to: "stats#active_users"
        get "stats/hourly", to: "stats#hourly"
        get "stats/daily", to: "stats#daily"
        get "stats/daily_by_tool", to: "stats#daily_by_tool"
        get "stats/tokens_by_provider", to: "stats#tokens_by_provider"
        get "stats/heatmap", to: "stats#heatmap"
        get "stats/risk_alerts",    to: "stats#risk_alerts"
        get "stats/daily_by_model", to: "stats#daily_by_model"
        get "stats/active_tools",  to: "stats#active_tools"

        # Tool-scoped stats
        get "stats/tools/:tool_name/overview",    to: "stats#tool_overview"
        get "stats/tools/:tool_name/models",      to: "stats#tool_models"
        get "stats/tools/:tool_name/users",       to: "stats#tool_users"
        get "stats/tools/:tool_name/daily",       to: "stats#tool_daily"
        get "stats/tools/:tool_name/event_types", to: "stats#tool_event_types"

        # Unified billing spend (normalized billing_line_items)
        get "billing/summary",     to: "billing#summary"
        get "billing/by_provider", to: "billing#by_provider"
        get "billing/coverage_by_connector", to: "billing#coverage_by_connector"
        get "billing/by_model",    to: "billing#by_model"
        get "billing/by_user",     to: "billing#by_user"
        get "billing/by_project",  to: "billing#by_project"
        get "billing/commits",             to: "billing#commits"
        get "billing/commits_by_project",  to: "billing#commits_by_project"
        get "billing/commits_by_user",     to: "billing#commits_by_user"
        get "billing/prs_by_project",      to: "billing#prs_by_project"
        get "billing/prs_by_user",         to: "billing#prs_by_user"
        get "billing/lines_by_project",    to: "billing#lines_by_project"
        get "billing/lines_by_user",       to: "billing#lines_by_user"
        get "billing/features_by_project",  to: "billing#features_by_project"
        get "billing/cost_commit_series",  to: "billing#cost_commit_series"
        get "billing/reconciliation", to: "billing#reconciliation"
        get "billing/health",      to: "billing#health"
        get "billing/trend",       to: "billing#trend"
        get "billing/users/:user_id", to: "billing#user_detail"
      end

      # OpenRouter Broadcast Webhook — receives OTLP per-request traces.
      # Each connector gets a unique webhook_token embedded in the URL for routing.
      # Public endpoint: no Keycloak JWT required.
      # Must be declared before the wildcard webhooks route.
      post "webhooks/openrouter_traces/:webhook_token", to: "openrouter_traces#receive"

      # Webhooks (outside organization scope, uses connector_id)
      post "webhooks/:provider/:connector_id", to: "webhooks#receive"

      # Public ingest endpoint — Bearer token auth, no JWT/org context
      post "ingest/events", to: "ingest#create"

      post "otel/logs", to: "otel#logs"
      post "otel/metrics", to: "otel#metrics"
      post "otel/traces", to: "otel#traces"

      # MCP integration: exchanges an authenticated OIDC session for a fresh
      # UserToolAccount ingest token. Called once by the MCP client after a
      # successful Keycloak device-flow login (see plan/tasks/07-mcp-auth.md).
      namespace :integrations do
        post "mcp/exchange", to: "mcp#exchange"
      end

      # Project lookup by git remote — Bearer ingest token auth, no JWT.
      # Must be declared before `resources :projects` so "lookup" isn't matched as an :id.
      get "projects/lookup", to: "project_lookup#show"

      # Project routes (can be accessed outside org context for personal projects)
      resources :projects, except: [ :index, :create ] do
        member do
          get :settings
          put "settings/:key", action: :update_setting
          delete "settings/:key", action: :destroy_setting
          get :stats
          get "stats/daily_by_tool", action: :daily_by_tool
          get "stats/commits_by_user", action: :commits_by_user
          get "stats/by_repository", action: :stats_by_repository
          get :retention_policy
          patch :retention_policy, action: :update_retention_policy
          post :link_jira
          post :link_linear
          post :sync_issues
          delete :unlink_issues
          post :favorite
          delete :favorite, action: :unfavorite
        end

        resources :issues, only: [ :index, :show ]

        # Project members
        resources :members, controller: "project_members" do
          collection { get :stats }
          member { get :breakdown }
        end

        # Project repositories
        resources :repositories do
          member do
            post :sync
          end
        end

        # Project AI provider connectors
        resources :connectors, controller: "project_connectors" do
          collection do
            # Copy the org OTLP ingest token from the project-level setup instructions,
            # gated by project role (owner/member yes, viewer no — AIX-864).
            get :otel_ingest_token
            post :sync_all
            # Boolean-only "OTLP connected in the org" signal readable by any project reader.
            get :otel_status
          end
          member do
            post :test
            post :sync
          end
        end

        # Project audit logs
        resources :audit_logs, controller: "project_audit_logs", only: [ :index ]
      end

      # Personal projects index
      get "projects", to: "projects#index"
      post "projects", to: "projects#create"

      # Public invitation routes (outside organization scope)
      get "invitations/check", to: "public_invitations#check"
      get "invitations/:token", to: "public_invitations#show"
      post "invitations/:token/accept", to: "public_invitations#accept"
    end
  end

  # ActionCable WebSocket endpoint
  mount ActionCable.server => "/cable"

  # Sidekiq Web UI (protected by admin auth)
  mount Sidekiq::Web => "/admin/sidekiq", constraints: AdminConstraint.new

  # Draw admin routes from separate file
  namespace :partner do
    namespace :v1 do
      post "connections/claim", to: "connections#claim"
      post "aixle_flow/logs", to: "aixle_flow_logs#create"
      post "aixle_flow/metrics", to: "aixle_flow_telemetry#metrics"
      post "aixle_flow/traces", to: "aixle_flow_telemetry#traces"

      resource :connection, only: :destroy, controller: "connection" do
        post :rotate
        get :projects
      end
    end
  end

  draw :admin_routes
end
