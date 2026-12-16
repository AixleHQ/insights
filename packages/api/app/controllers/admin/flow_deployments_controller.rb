# frozen_string_literal: true

module Admin
  class FlowDeploymentsController < ApplicationController
    skip_before_action :log_admin_action, only: :create

    def create
      deployment, raw_secret = FlowDeployment.register!(**deployment_params.to_h.symbolize_keys.slice(:name, :kind))
      log_deployment_action("create", deployment)
      flash[:notice] = secret_notice("Deployment registered.", raw_secret)
      redirect_to admin_flow_deployment_path(deployment)
    rescue ActiveRecord::RecordInvalid => e
      render :new, locals: { page: Administrate::Page::Form.new(dashboard, e.record) }, status: :unprocessable_entity
    end

    def rotate_secret
      deployment = requested_resource
      raw_secret = deployment.rotate_secret!
      log_deployment_action("rotate_secret", deployment)
      flash[:notice] = secret_notice("Secret rotated. The previous secret stays valid for 24 hours.", raw_secret)
      redirect_to admin_flow_deployment_path(deployment)
    end

    def disable
      deployment = requested_resource
      deployment.disable!
      log_deployment_action("disable", deployment)
      redirect_to admin_flow_deployment_path(deployment), notice: "Deployment disabled. New claims are refused; existing connections keep working."
    end

    def enable
      deployment = requested_resource
      deployment.enable!
      log_deployment_action("enable", deployment)
      redirect_to admin_flow_deployment_path(deployment), notice: "Deployment enabled."
    end

    private

    def deployment_params
      params.require(:flow_deployment).permit(:name, :kind)
    end

    def secret_notice(message, raw_secret)
      safe_secret = ERB::Util.html_escape(raw_secret)
      "#{message} Secret (shown once, copy it now): <code>#{safe_secret}</code>"
    end

    def log_deployment_action(action, deployment)
      AdminAuditLog.log_action(
        admin_user: current_admin_user,
        action: action,
        resource: deployment,
        request: request
      )
    end

    def dashboard_class
      FlowDeploymentDashboard
    end

    def resource_class
      FlowDeployment
    end

    def resource_name
      "flow_deployment"
    end

    def scoped_resource
      resource_class.order(created_at: :desc)
    end
  end
end
