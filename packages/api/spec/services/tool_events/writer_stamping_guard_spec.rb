# frozen_string_literal: true

require "rails_helper"

RSpec.describe "tool_events writers stamp the canonical columns" do
  WRITER_PATTERN = /ToolEvent\.create!\(|tool_events\.create!\(|ConnectorUpsert\.call\(|PullRequestUpsert\.call\(|ToolEvent\.find_or_(initialize|create)_by\(|ToolEvent\.(insert_all|upsert_all)!?\(|INSERT INTO\s+\S*tool_events/
  STAMP_PATTERN = /ingest_channel|CanonicalColumns/

  def writer_sites
    (Dir[Rails.root.join("app/**/*.rb")] + [ Rails.root.join("db/seeds.rb").to_s ]).flat_map do |path|
      next [] if path.include?("/app/services/tool_events/")

      lines = File.readlines(path)
      lines.each_index.filter_map do |index|
        next unless lines[index].match?(WRITER_PATTERN)

        window = lines[index, 30].join
        [ "#{path.sub("#{Rails.root}/", '')}:#{index + 1}", window ]
      end
    end
  end

  it "finds the writers (sanity check on the scan)" do
    expect(writer_sites.size).to be >= 18
  end

  it "has an ingest_channel at every direct writer call site" do
    missing = writer_sites.reject { |_site, window| window.match?(STAMP_PATTERN) }.map(&:first)

    expect(missing).to be_empty, "writers without a canonical ingest_channel:\n  #{missing.join("\n  ")}"
  end
end
