# frozen_string_literal: true

require "rails_helper"

RSpec.describe WebStatementTimeout do
  around do |example|
    original = described_class.milliseconds
    example.run
  ensure
    described_class.milliseconds = original
  end

  def fresh_connection_timeout
    adapter = ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.new(ActiveRecord::Base.connection_db_config.configuration_hash)
    adapter.select_value("SHOW statement_timeout")
  ensure
    adapter&.disconnect!
  end

  it "is off outside the web server, so migrations and Sidekiq keep no timeout" do
    described_class.configure(milliseconds: "1500", server: nil)

    expect(described_class.milliseconds).to be_nil
    expect(fresh_connection_timeout).to eq("0")
  end

  it "is off when the variable is unset or not a positive number" do
    [ nil, "", "0", "abc" ].each do |value|
      described_class.configure(milliseconds: value, server: Class.new)
      expect(described_class.milliseconds).to be_nil
    end
  end

  it "sets the timeout on every new connection of the web server" do
    described_class.configure(milliseconds: "1500", server: Class.new)

    expect(fresh_connection_timeout).to eq("1500ms")
  end
end
