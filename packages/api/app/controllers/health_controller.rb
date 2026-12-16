class HealthController < ApplicationController
  skip_before_action :throttle_user_requests!
  skip_before_action :authenticate_user!
  skip_before_action :set_current_organization

  # A database probe may wait this long for the query; the pool checkout is bounded too.
  DB_PROBE_TIMEOUT_MS = 2000

  def show
    render json: {
      status: "ok",
      timestamp: Time.current.iso8601,
      version: Rails.version
    }
  end

  # GET /health/db — 200 only when this process can run a query (FLOW-356). On
  # 2026-12-04 /up kept answering 200 while every database request failed, so the load
  # balancer never replaced the task. Point the target group's health check here.
  def db
    ActiveRecord::Base.transaction do
      connection = ActiveRecord::Base.connection
      connection.execute("SET LOCAL statement_timeout = #{DB_PROBE_TIMEOUT_MS}")
      connection.select_value("SELECT 1")
    end
    render json: { status: "ok", timestamp: Time.current.iso8601 }
  rescue StandardError => e
    Rails.logger.warn("[Health] event=db_probe_failed error=#{e.class.name}")
    render json: { status: "unavailable", error: e.class.name }, status: :service_unavailable
  end
end
