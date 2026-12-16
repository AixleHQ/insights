# frozen_string_literal: true

require "rails_helper"

# AIX-858. Wired into Rollbar's exception_level_filters for NameError: must silence
# the orphaned-job dispatch NameError, leave every other NameError reportable, never raise.
RSpec.describe OrphanedJobNameErrorFilter do
  describe ".level_for" do
    it "ignores a NameError for a job class that no longer exists" do
      error = NameError.new("uninitialized constant PersonalThresholdEvaluationJob")

      expect(described_class.level_for(error)).to eq("ignore")
    end

    it "ignores a namespaced orphaned constant" do
      error = NameError.new("uninitialized constant Foo::GoneJob")

      expect(described_class.level_for(error)).to eq("ignore")
    end

    it "still reports a NameError whose constant actually resolves" do
      # CostAlertJob is a real, loadable worker — a NameError naming it is a real
      # bug surfacing mid-job, not an orphaned dispatch.
      error = NameError.new("uninitialized constant CostAlertJob")

      expect(described_class.level_for(error)).to eq("error")
    end

    it "still reports a NameError that is not an uninitialized-constant message" do
      error = NameError.new("undefined local variable or method `foo'")

      expect(described_class.level_for(error)).to eq("error")
    end

    it "reports (fails open) when the message is nil" do
      error = NameError.new(nil)

      expect(described_class.level_for(error)).to eq("error")
    end

    it "does not raise on an arbitrary exception shape" do
      expect { described_class.level_for(StandardError.new("boom")) }.not_to raise_error
      expect(described_class.level_for(StandardError.new("boom"))).to eq("error")
    end
  end
end
