# frozen_string_literal: true

require "rails_helper"

# ActiveRecord::StatementInvalid: demote a PG::OutOfMemory cause to warning so the
# tool_events dedup storm can't flood the error stream; any other cause stays at
# error; never raise.
RSpec.describe ToolEventOomFilter do
  def statement_invalid_with(cause)
    error = ActiveRecord::StatementInvalid.new("PG::OutOfMemory: ERROR:  out of memory")
    allow(error).to receive(:cause).and_return(cause)
    error
  end

  describe ".level_for" do
    it "demotes a StatementInvalid caused by PG::OutOfMemory to warning" do
      error = statement_invalid_with(PG::OutOfMemory.new("out of memory"))

      expect(described_class.level_for(error)).to eq("warning")
    end

    it "keeps a StatementInvalid with an unrelated cause at error" do
      error = statement_invalid_with(PG::UniqueViolation.new("duplicate key"))

      expect(described_class.level_for(error)).to eq("error")
    end

    it "keeps a StatementInvalid with no cause at error" do
      error = statement_invalid_with(nil)

      expect(described_class.level_for(error)).to eq("error")
    end

    it "does not raise on an arbitrary exception shape" do
      expect { described_class.level_for(StandardError.new("boom")) }.not_to raise_error
      expect(described_class.level_for(StandardError.new("boom"))).to eq("error")
    end
  end
end
