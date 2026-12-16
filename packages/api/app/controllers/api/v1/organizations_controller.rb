# frozen_string_literal: true

module Api
  module V1
    class OrganizationsController < BaseController
      before_action :set_organization, only: %i[show update destroy retention_policy update_retention_policy retention_preview settings update_setting destroy_setting]

      # GET /api/v1/organizations
      # Active-only for all app JWT users (including global admins). Inactive orgs are
      # managed via Administrate, not the user-facing API.
      def index
        orgs = authorized_scope(Organization.active).includes(:organization_settings).order(:name)
        render_collection(orgs, OrganizationSerializer)
      end

      # GET /api/v1/organizations/:id
      def show
        authorize! @organization
        render_resource(@organization, OrganizationFullSerializer)
      end

      # POST /api/v1/organizations
      def create
        @organization = Organization.new(organization_params)
        authorize! @organization

        Organization.transaction do
          @organization.save!
          # Make the creator an owner
          @organization.organization_memberships.create!(user: current_user, role: "owner")
        end

        render_created(@organization, OrganizationSerializer)
      rescue ActiveRecord::RecordInvalid => e
        render json: {
          error: "Unprocessable Entity",
          errors: format_validation_errors(e.record.errors)
        }, status: :unprocessable_content
      end

      # PATCH /api/v1/organizations/:id
      def update
        authorize! @organization

        tracked_changes = organization_params.to_h.each_with_object({}) do |(key, value), changes|
          old = @organization.public_send(key)
          changes[key] = { before: old, after: value } if old != value
        end

        if @organization.update(organization_params)
          OrganizationAuditLog.log(
            organization: @organization,
            actor: current_user,
            action: "settings.update",
            resource: @organization,
            tracked_changes: tracked_changes,
            request: request
          )
          render_resource(@organization, OrganizationSerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(@organization.errors)
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/organizations/:id
      def destroy
        authorize! @organization
        @organization.destroy!
        render_no_content
      end

      # GET /api/v1/organizations/:id/retention_policy
      def retention_policy
        authorize! (@organization.retention_policy || OrganizationRetentionPolicy.new(organization: @organization)), to: :show?
        render_resource(@organization.retention_policy, OrganizationRetentionPolicySerializer)
      end

      # PATCH /api/v1/organizations/:id/retention_policy
      def update_retention_policy
        authorize! (@organization.retention_policy || OrganizationRetentionPolicy.new(organization: @organization)), to: :update?

        policy = @organization.retention_policy || @organization.build_retention_policy
        changes_before = policy.attributes.slice(*retention_policy_params.keys)

        if policy.update(retention_policy_params)
          AuditLogRetentionPolicyLogger.log!(
            organization: @organization,
            actor: current_user,
            policy: policy,
            param_keys: retention_policy_params.keys,
            changes_before: changes_before,
            request: request
          )
          render_resource(policy, OrganizationRetentionPolicySerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(policy.errors)
          }, status: :unprocessable_content
        end
      end

      # GET /api/v1/organizations/:id/retention_preview
      def retention_preview
        authorize! @organization, to: :retention_preview?

        cutoff = RetentionService.retention_cutoff(@organization, :tool_events_retention)

        if cutoff.nil?
          render_resource(
            RetentionPreviewSerializer::Payload.new(cutoff_date: nil, estimated_records: nil),
            RetentionPreviewSerializer
          )
          return
        end

        estimated = begin
          Timeout.timeout(3) do
            ToolEvent.for_organization(@organization).before_cutoff(cutoff).count
          end
        rescue Timeout::Error
          nil
        end

        render_resource(
          RetentionPreviewSerializer::Payload.new(
            cutoff_date: cutoff.to_date.iso8601,
            estimated_records: estimated
          ),
          RetentionPreviewSerializer
        )
      end

      # GET /api/v1/organizations/:id/settings
      def settings
        authorize! @organization, to: :settings?
        settings = @organization.organization_settings.order(:key)
        render json: {
          data: OrganizationSettingSerializer.new(settings).serialize
        }
      end

      # PUT /api/v1/organizations/:id/settings/:key
      def update_setting
        authorize! @organization, to: :settings?

        setting = @organization.organization_settings.find_or_initialize_by(key: params[:key])
        action = setting.new_record? ? "settings.create" : "settings.update"
        old_value = setting.value

        if params[:key] == "timezone"
          tz = params[:value].to_s
          unless TZInfo::Timezone.all_identifiers.include?(tz)
            render json: { error: "Invalid timezone" }, status: :unprocessable_content
            return
          end
          setting.value = tz
        else
          setting.value = params[:value]
        end

        if setting.save
          OrganizationAuditLog.log(
            organization: @organization,
            actor: current_user,
            action: action,
            resource: setting,
            tracked_changes: { key: params[:key], before: old_value, after: setting.value },
            request: request
          )
          render_resource(setting, OrganizationSettingSerializer)
        else
          render json: {
            error: "Unprocessable Entity",
            errors: format_validation_errors(setting.errors)
          }, status: :unprocessable_content
        end
      end

      # DELETE /api/v1/organizations/:id/settings/:key
      def destroy_setting
        authorize! @organization, to: :settings?

        setting = @organization.organization_settings.find_by!(key: params[:key])
        setting.destroy!

        OrganizationAuditLog.log(
          organization: @organization,
          actor: current_user,
          action: "settings.delete",
          resource: setting,
          tracked_changes: { key: params[:key], before: setting.value },
          request: request
        )

        render_no_content
      end

      private

      def set_organization
        @organization = authorized_scope(Organization.all).includes(:retention_policy, :organization_settings).find(params[:id])
        reject_inactive_organization!(@organization)
      end

      def organization_params
        params.permit(:name, :slug, :description, :is_active)
      end

      def retention_policy_params
        params.permit(:raw_event_ttl, :tool_events_retention, :hourly_aggregate_retention,
                      :daily_aggregate_retention, :retention_reason,
                      :cost_threshold_cents, :token_threshold, :alert_enabled)
      end
    end
  end
end
