# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "flow_uat rake tasks" do
  before(:all) do
    Rails.application.load_tasks
  end

  let(:seed) { Rake::Task["flow_uat:seed"] }
  let(:cleanup) { Rake::Task["flow_uat:cleanup"] }
  let(:name) { FlowUat::DEPLOYMENT_NAME }
  let(:organization) { create(:organization) }

  before do
    seed.reenable
    cleanup.reenable
  end

  after { ENV.delete("ROTATE") }

  def run(task)
    out = StringIO.new
    original = $stdout
    $stdout = out
    task.reenable
    task.invoke
    out.string
  ensure
    $stdout = original
  end

  def extract_secret(output)
    output[/secret \(shown once[^:]*: (\S+)/, 1]
  end

  def flow_connector(deployment, status: "connected", company: SecureRandom.hex(4))
    create(:organization_connector, :aixle_flow,
      organization: create(:organization), status: status,
      config: { "flow_deployment_id" => deployment.id, "flow_company_id" => company, "flow_company_name" => "Acme" })
  end

  def redeemed_code(deployment)
    record, = FlowPairingCode.issue!(organization: organization, user: create(:user))
    record.update!(redeemed_by_flow_deployment: deployment, redeemed_at: Time.current)
    record
  end

  describe "flow_uat:seed" do
    it "creates the UAT deployment and prints a working id and secret" do
      output = run(seed)

      deployment = FlowDeployment.find_by!(name: name)
      expect(FlowDeployment.where(name: name).count).to eq(1)
      expect(deployment.kind).to eq("self_hosted")
      expect(output).to include(deployment.id)
      secret = extract_secret(output)
      expect(secret).to be_present
      expect(FlowDeployment.authenticate(deployment.id, secret)).to eq(deployment)
    end

    it "is idempotent and does not reprint the secret" do
      first = run(seed)
      deployment = FlowDeployment.find_by!(name: name)
      second = run(seed)

      expect(FlowDeployment.where(name: name).count).to eq(1)
      expect(second).to include(deployment.id)
      expect(second).to include("cannot be shown again")
      expect(second).not_to include(extract_secret(first))
    end

    it "rotates the secret with ROTATE=1 and keeps the old one valid during grace" do
      first_secret = extract_secret(run(seed))
      deployment = FlowDeployment.find_by!(name: name)

      ENV["ROTATE"] = "1"
      output = run(seed)
      new_secret = extract_secret(output)

      expect(new_secret).to be_present
      expect(new_secret).not_to eq(first_secret)
      expect(FlowDeployment.authenticate(deployment.id, new_secret)).to eq(deployment)
      expect(FlowDeployment.authenticate(deployment.id, first_secret)).to eq(deployment)
      expect(FlowDeployment.where(name: name).count).to eq(1)
    end

    it "re-enables a disabled UAT deployment without creating another" do
      deployment = create(:flow_deployment, :disabled, name: name, kind: "self_hosted")

      output = run(seed)

      expect(output).to include("re-enabled")
      expect(deployment.reload).not_to be_disabled
      expect(FlowDeployment.where(name: name).count).to eq(1)
    end

    it "keeps the raw secret out of the Rails logger and audit logs" do
      buffer = StringIO.new
      logger = ActiveSupport::Logger.new(buffer)
      logger.level = Logger::DEBUG
      allow(Rails).to receive(:logger).and_return(logger)

      output = nil
      expect { output = run(seed) }.not_to change(AdminAuditLog, :count)

      secret = extract_secret(output)
      expect(secret).to be_present
      expect(buffer.string).not_to include(secret)
    end

    it "aborts in production without ALLOW_FLOW_UAT and changes nothing" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))

      expect { run(seed) }.to raise_error(SystemExit)
      expect(FlowDeployment.where(name: name)).to be_empty
    end

    it "runs in production with ALLOW_FLOW_UAT=1" do
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))
      ENV["ALLOW_FLOW_UAT"] = "1"

      run(seed)

      expect(FlowDeployment.where(name: name).count).to eq(1)
    ensure
      ENV.delete("ALLOW_FLOW_UAT")
    end
  end

  describe "flow_uat:cleanup" do
    it "removes the UAT deployment, its connectors (incl. disconnected) and redeemed codes" do
      deployment = create(:flow_deployment, name: name, kind: "self_hosted")
      flow_connector(deployment)
      flow_connector(deployment, status: "disconnected")
      redeemed_code(deployment)

      output = run(cleanup)

      expect(output).to include("1 deployment(s), 2 connector(s), 1 pairing code(s)")
      expect(FlowDeployment.where(id: deployment.id)).to be_empty
      expect(OrganizationConnector.where(connector_type: "aixle_flow")).to be_empty
      expect(FlowPairingCode.count).to eq(0)
    end

    it "leaves every row not tied to the UAT deployment untouched" do
      deployment = create(:flow_deployment, name: name, kind: "self_hosted")
      flow_connector(deployment)
      redeemed_code(deployment)

      other = create(:flow_deployment, name: "staging-uat")
      other_connector = flow_connector(other)
      other_code = redeemed_code(other)
      otel = create(:organization_connector, connector_type: "otel", organization: organization)
      unredeemed, = FlowPairingCode.issue!(organization: organization, user: create(:user))

      run(cleanup)

      expect(FlowDeployment.where(id: other.id)).to exist
      expect(OrganizationConnector.where(id: [ other_connector.id, otel.id ]).count).to eq(2)
      expect(FlowPairingCode.where(id: [ other_code.id, unredeemed.id ]).count).to eq(2)
    end

    it "prints 'nothing to clean' when there is no UAT deployment" do
      other = create(:flow_deployment, name: "staging-uat")

      output = nil
      expect { output = run(cleanup) }.not_to change { [ FlowDeployment.count, OrganizationConnector.count ] }

      expect(output).to include("nothing to clean")
      expect(FlowDeployment.where(id: other.id)).to exist
    end

    it "rolls everything back when a delete fails" do
      deployment = create(:flow_deployment, name: name, kind: "self_hosted")
      connector = flow_connector(deployment)
      code = redeemed_code(deployment)

      block = -> { throw :abort }
      FlowDeployment.set_callback(:destroy, :before, &block)
      begin
        expect { run(cleanup) }.to raise_error(ActiveRecord::RecordNotDestroyed)
      ensure
        FlowDeployment.skip_callback(:destroy, :before, block)
      end

      expect(FlowDeployment.where(id: deployment.id)).to exist
      expect(OrganizationConnector.where(id: connector.id)).to exist
      expect(FlowPairingCode.where(id: code.id)).to exist
    end

    it "aborts in production without ALLOW_FLOW_UAT and changes nothing" do
      deployment = create(:flow_deployment, name: name, kind: "self_hosted")
      allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new("production"))

      expect { run(cleanup) }.to raise_error(SystemExit)
      expect(FlowDeployment.where(id: deployment.id)).to exist
    end
  end
end
