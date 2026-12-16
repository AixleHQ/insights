# frozen_string_literal: true

require "rails_helper"

RSpec.describe AttributionRun do
  let(:organization) { create(:organization) }
  let(:run) { described_class.new(organization) }

  def stamp(requested: nil, started: nil, finished: nil)
    organization.update_columns(attribution_requested_at: requested, attribution_started_at: started,
                                attribution_finished_at: finished)
  end

  describe "#status" do
    it "is idle before anything ran" do
      expect(run.status).to eq("idle")
    end

    it "is queued between a request and the job starting" do
      stamp(requested: 1.minute.ago, started: 2.hours.ago, finished: 2.hours.ago)
      expect(run.status).to eq("queued")
    end

    it "is running once started and not yet finished" do
      stamp(requested: 2.minutes.ago, started: 1.minute.ago, finished: 3.hours.ago)
      expect(run.status).to eq("running")
    end

    it "is idle once finished after starting" do
      stamp(requested: 3.minutes.ago, started: 2.minutes.ago, finished: 1.minute.ago)
      expect(run.status).to eq("idle")
    end

    it "treats a run started over an hour ago without finishing as abandoned" do
      stamp(started: 61.minutes.ago)
      expect(run.status).to eq("idle")
    end

    it "treats a request never picked up within an hour as abandoned" do
      stamp(requested: 61.minutes.ago)
      expect(run.status).to eq("idle")
    end
  end

  describe "#cooldown_until" do
    it "is a minute after the last request while that minute lasts" do
      requested = 20.seconds.ago
      stamp(requested: requested)
      expect(run.cooldown_until).to be_within(1.second).of(requested + 1.minute)
    end

    it "is nil once the minute has passed" do
      stamp(requested: 2.minutes.ago)
      expect(run.cooldown_until).to be_nil
    end
  end

  describe "#finish!" do
    it "stores only the counters and the error" do
      run.finish!({ correlated: 3, failed: 1, projects_correlated: 2, extra: "x" })

      expect(organization.reload.attribution_last_result)
        .to eq("correlated" => 3, "failed" => 1, "projects_correlated" => 2, "error" => nil)
      expect(organization.attribution_finished_at).to be_present
    end
  end
end
