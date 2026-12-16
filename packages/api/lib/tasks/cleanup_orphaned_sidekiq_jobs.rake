# frozen_string_literal: true

require "sidekiq/api"

namespace :db90 do
  desc <<~DESC
    Remove orphaned Sidekiq jobs whose worker class no longer exists.

    When a worker is renamed/removed (a staging reset is the usual cause) its jobs
    linger in Redis, keep raising NameError on dispatch, retry, and flood Rollbar
    (AIX-858). Sweeps every queue plus the retry/scheduled/dead sets and deletes
    only jobs whose class does not resolve.

    Usage:
      rails db90:cleanup_orphaned_sidekiq_jobs           # live run, deletes
      rails db90:cleanup_orphaned_sidekiq_jobs[dry_run]  # report only
  DESC
  task :cleanup_orphaned_sidekiq_jobs, [ :dry_run ] => :environment do |_t, args|
    dry_run = args[:dry_run].to_s.strip.downcase == "dry_run"
    prefix  = "[db90:cleanup_orphaned_sidekiq_jobs]#{dry_run ? ' [DRY RUN]' : ''}"

    resolves = lambda do |class_name|
      Object.const_get(class_name)
      true
    rescue NameError
      false
    end

    deleted = Hash.new(0)
    scanned = 0

    sweep = lambda do |enumerable, label|
      enumerable.each do |job|
        scanned += 1
        klass = job.klass.to_s
        next if klass.empty? || resolves.call(klass)

        deleted[klass] += 1
        job.delete unless dry_run
      end
      puts "#{prefix} swept #{label}"
    end

    puts "#{prefix} Starting sweep"

    Sidekiq::Queue.all.each { |queue| sweep.call(queue, "queue=#{queue.name}") }
    sweep.call(Sidekiq::RetrySet.new, "retry set")
    sweep.call(Sidekiq::ScheduledSet.new, "scheduled set")
    sweep.call(Sidekiq::DeadSet.new, "dead set")

    puts ""
    puts "#{prefix} Jobs scanned: #{scanned}"
    if deleted.empty?
      puts "#{prefix} No orphaned jobs found."
    else
      total = deleted.values.sum
      puts "#{prefix} Orphaned jobs #{dry_run ? 'found' : 'deleted'}: #{total}"
      deleted.sort_by { |_, count| -count }.each do |klass, count|
        puts "#{prefix}   #{klass}: #{count}"
      end
    end
    puts "#{prefix} Done"
  end
end
