# frozen_string_literal: true

require "rails_helper"

# RedisClient::ReadTimeoutError: silence the benign Sidekiq fetch-loop timeout,
# keep a timeout raised inside a job reportable, never raise.
RSpec.describe RedisFetchTimeoutFilter do
  def timeout_with(backtrace)
    error = RedisClient::ReadTimeoutError.new("Waited 5 seconds")
    error.set_backtrace(backtrace)
    error
  end

  describe ".level_for" do
    it "ignores a timeout raised from Sidekiq's blocking fetch loop" do
      error = timeout_with([
        "/gems/redis-client-0.26.3/lib/redis_client/ruby_connection/buffered_io.rb:214:in 'fill_buffer'",
        "/gems/sidekiq-8.1.0/lib/sidekiq/fetch.rb:48:in 'block in retrieve_work'",
        "/gems/sidekiq-8.1.0/lib/sidekiq/processor.rb:92:in 'get_one'"
      ])

      expect(described_class.level_for(error)).to eq("ignore")
    end

    it "still reports a timeout raised from inside a job (real Redis call mid-work)" do
      error = timeout_with([
        "/gems/redis-client-0.26.3/lib/redis_client/ruby_connection/buffered_io.rb:214:in 'fill_buffer'",
        "/app/app/jobs/ai_usage_sync_job.rb:120:in 'perform'",
        "/gems/sidekiq-8.1.0/lib/sidekiq/processor.rb:200:in 'execute_job'"
      ])

      expect(described_class.level_for(error)).to eq("error")
    end

    it "reports (fails open) when the backtrace is nil" do
      error = timeout_with(nil)

      expect(described_class.level_for(error)).to eq("error")
    end

    it "does not raise on an arbitrary exception shape" do
      expect { described_class.level_for(StandardError.new("boom")) }.not_to raise_error
      expect(described_class.level_for(StandardError.new("boom"))).to eq("error")
    end
  end
end
