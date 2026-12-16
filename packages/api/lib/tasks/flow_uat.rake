# frozen_string_literal: true

module FlowUat
  DEPLOYMENT_NAME = "FLOW-135 UAT deployment"
  KIND = "self_hosted"
  ID_ITEM = "FLOW_UAT_DEPLOYMENT_ID"
  SECRET_ITEM = "FLOW_UAT_DEPLOYMENT_SECRET"

  module_function

  def guard!(task_name)
    return if Rails.env.development? || Rails.env.staging? || Rails.env.test? || ENV["ALLOW_FLOW_UAT"].present?

    abort "[#{task_name}] Refusing to run in #{Rails.env} " \
          "(set ALLOW_FLOW_UAT=1 only if you intend this)."
  end

  def deployments
    FlowDeployment.where(name: DEPLOYMENT_NAME)
  end

  # The raw secret goes to $stdout only. Never route it through Rails.logger.
  def print_secret(deployment, secret)
    $stdout.puts "[flow_uat:seed] deployment id: #{deployment.id}"
    $stdout.puts "[flow_uat:seed] deployment secret (shown once, store it now): #{secret}"
    $stdout.puts "[flow_uat:seed] Store them as Flow config items #{ID_ITEM} / #{SECRET_ITEM}."
  end
end

namespace :flow_uat do
  desc <<~DESC
    Create (idempotently) the Flow UAT deployment "#{FlowUat::DEPLOYMENT_NAME}" (kind self_hosted).

    First run prints the deployment id and its secret once to stdout (never to the Rails logger).
    Re-run: creates nothing, prints the existing id and says the secret cannot be shown again
    (only its hash is stored); re-enables the deployment if it was disabled.
    ROTATE=1 issues a new secret (old one stays valid for 24 h) and prints it.

    Usage:
      rails flow_uat:seed
      ROTATE=1 rails flow_uat:seed

    Allowed environments: development, staging, test (set ALLOW_FLOW_UAT=1 to override).
  DESC
  task seed: :environment do
    FlowUat.guard!("flow_uat:seed")

    deployment = nil
    secret = nil
    created = false
    enabled = false

    FlowDeployment.transaction do
      # Serialise concurrent seeds: there is no unique index on name.
      FlowDeployment.connection.execute("SELECT pg_advisory_xact_lock(hashtext('flow_uat:seed'))")

      deployment = FlowUat.deployments.order(:created_at).first
      if deployment.nil?
        deployment, secret = FlowDeployment.register!(name: FlowUat::DEPLOYMENT_NAME, kind: FlowUat::KIND)
        created = true
      else
        if deployment.disabled?
          deployment.enable!
          enabled = true
        end
        secret = deployment.rotate_secret! if ENV["ROTATE"].present?
      end
    end

    if created
      $stdout.puts "[flow_uat:seed] created #{FlowUat::DEPLOYMENT_NAME.inspect}"
      FlowUat.print_secret(deployment, secret)
    else
      $stdout.puts "[flow_uat:seed] deployment already exists, nothing created"
      $stdout.puts "[flow_uat:seed] re-enabled the disabled deployment" if enabled
      if secret
        $stdout.puts "[flow_uat:seed] secret rotated (previous secret valid for 24 h)"
        FlowUat.print_secret(deployment, secret)
      else
        $stdout.puts "[flow_uat:seed] deployment id: #{deployment.id}"
        $stdout.puts "[flow_uat:seed] the secret cannot be shown again (only its hash is stored); " \
                     "run with ROTATE=1 for a new one"
      end
    end
  end

  desc <<~DESC
    Remove the Flow UAT deployment "#{FlowUat::DEPLOYMENT_NAME}" and everything created from it:
    its aixle_flow connectors (including disconnected ones) and the pairing codes it redeemed.
    Runs in one transaction. Unredeemed pairing codes are not linked to a deployment and expire on their own.

    Usage:
      rails flow_uat:cleanup

    Allowed environments: development, staging, test (set ALLOW_FLOW_UAT=1 to override).
  DESC
  task cleanup: :environment do
    FlowUat.guard!("flow_uat:cleanup")

    ids = FlowUat.deployments.pluck(:id)
    if ids.empty?
      $stdout.puts "[flow_uat:cleanup] nothing to clean"
      next
    end

    connectors = codes = 0
    ActiveRecord::Base.transaction do
      ids.each do |deployment_id|
        scope = OrganizationConnector.where(connector_type: "aixle_flow")
                                     .where("config ->> 'flow_deployment_id' = ?", deployment_id)
        connectors += scope.destroy_all.size
        codes += FlowPairingCode.where(redeemed_by_flow_deployment_id: deployment_id).delete_all
      end
      FlowDeployment.where(id: ids).find_each(&:destroy!)
    end

    $stdout.puts "[flow_uat:cleanup] removed #{ids.size} deployment(s), #{connectors} connector(s), #{codes} pairing code(s)"
  end
end
