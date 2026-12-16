# frozen_string_literal: true

# Switch-off of the org-level OTLP token (FLOW-222). Personal otel tokens replace it;
# once switched off the org token answers 401 and the rejected-token tracking shows
# the org owner who still uses it. Per-org: also POST .../connectors/:id/disable as
# Super Admin. Both tasks are idempotent.
namespace :otel do
  namespace :org_tokens do
    def otel_org_connectors(target)
      scope = OrganizationConnector.by_type("otel")
      return scope if target.to_s == "all"
      raise ArgumentError, "pass an organization id or `all`" if target.blank?

      scope.where(organization_id: target)
    end

    def otel_org_token_switch(target, action:)
      count = 0
      otel_org_connectors(target).find_each do |connector|
        next if action == "disable" && connector.status == "disconnected"
        next if action == "enable" && connector.is_active? && connector.status != "disconnected"

        action == "disable" ? connector.mark_disconnected! : connector.reactivate!
        OrganizationAuditLog.log(
          organization: connector.organization,
          actor: nil,
          action: "connector.#{action}",
          resource: connector,
          tracked_changes: { source: "rake" }
        )
        count += 1
      end
      puts "[otel:org_tokens:#{action}] connectors_changed=#{count}"
    end

    desc "Switch OFF the org-level OTLP token: otel:org_tokens:disable[<org_id>|all]"
    task :disable, [ :target ] => :environment do |_t, args|
      otel_org_token_switch(args[:target], action: "disable")
    end

    desc "Switch the org-level OTLP token back ON: otel:org_tokens:enable[<org_id>|all]"
    task :enable, [ :target ] => :environment do |_t, args|
      otel_org_token_switch(args[:target], action: "enable")
    end
  end
end
