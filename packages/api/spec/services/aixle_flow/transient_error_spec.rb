# frozen_string_literal: true

require "rails_helper"

RSpec.describe AixleFlow::TransientError do
  def wrapped(outer_class, inner)
    raise inner
  rescue StandardError
    begin
      raise outer_class, "wrapped"
    rescue StandardError => e
      e
    end
  end

  it "matches unavailable database, Redis and network errors" do
    [
      ActiveRecord::ConnectionNotEstablished.new,
      ActiveRecord::ConnectionTimeoutError.new,
      ActiveRecord::QueryCanceled.new,
      ActiveRecord::Deadlocked.new,
      PG::ConnectionBad.new,
      Timeout::Error.new,
      Errno::ECONNRESET.new,
      Net::ReadTimeout.new
    ].each { |error| expect(described_class.transient?(error)).to be(true), error.class.name }
  end

  it "matches an error whose cause is one" do
    expect(described_class.transient?(wrapped(ActiveRecord::StatementInvalid, PG::ConnectionBad.new("eof")))).to be(true)
  end

  it "does not match errors in the data" do
    [ ActiveRecord::StatementInvalid.new("invalid input syntax"), NoMethodError.new, ArgumentError.new, KeyError.new ]
      .each { |error| expect(described_class.transient?(error)).to be(false), error.class.name }
  end

  it "works in a rescue clause" do
    caught = begin
      raise ActiveRecord::ConnectionNotEstablished
    rescue described_class
      :transient
    end

    expect(caught).to eq(:transient)
  end
end
