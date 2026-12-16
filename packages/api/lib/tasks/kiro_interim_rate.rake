# frozen_string_literal: true

# Kiro interim credit rate (US 37 / A18). Replaced when AIX-873 lands.
namespace :db90 do
  desc <<~DESC
    Re-price historical Kiro events at the included-credit rate ($0.02 per credit).
    Dry-run by default: pass `false` to write. Idempotent; skips rows without kiro.credits
    and non-Kiro rows; re-projects billing line items for the touched days.

      rails "db90:reprice_kiro_events"         # dry run (default)
      rails "db90:reprice_kiro_events[false]"  # live run
  DESC
  task :reprice_kiro_events, [ :dry_run ] => :environment do |_t, args|
    dry_run = args[:dry_run].to_s.strip.downcase != "false"
    result = ToolEvents::KiroReprice.call(dry_run: dry_run)
    puts "[db90:reprice_kiro_events] #{dry_run ? 'DRY RUN ' : ''}candidates=#{result.candidates} " \
         "updated=#{result.updated} sum_before=#{result.before_usd.round(6)} sum_after=#{result.after_usd.round(6)}"
    result.errors.each { |e| warn "[db90:reprice_kiro_events] ERROR #{e}" }
  end

  desc <<~DESC
    Seed card-53 Kiro verification events for one organization (staging verification only).
    Builds events through the real KiroEventBuilder from spec/fixtures/otel/kiro-otlp-logs.json,
    adds one old-rate ($0.04/credit) row, and re-projects billing. Idempotent. All rows carry
    metadata test_marker=card-53.

      rails "db90:kiro_interim_rate_seed[org_slug]"
  DESC
  task :kiro_interim_rate_seed, [ :org_slug ] => :environment do |_t, args|
    count = KiroInterimRateSeed.seed!(args[:org_slug])
    puts "[db90:kiro_interim_rate_seed] events=#{count}"
  end

  desc "Remove card-53 Kiro verification events (test_marker=card-53) and re-project billing."
  task :kiro_interim_rate_cleanup, [ :org_slug ] => :environment do |_t, args|
    count = KiroInterimRateSeed.cleanup!(args[:org_slug])
    puts "[db90:kiro_interim_rate_cleanup] deleted=#{count}"
  end
end
