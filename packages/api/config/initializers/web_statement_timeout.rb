# frozen_string_literal: true

# Statement timeout for the web server only (FLOW-356), opt-in through
# WEB_DB_STATEMENT_TIMEOUT_MS on the api service.
#
# A slow read then fails fast and frees its pool slot instead of holding it while other
# requests queue behind it (2026-12-04: queries of a few milliseconds took 3-14 s and
# every database request answered 500). Only `rails server` gets it: db:prepare and
# db:migrate run with the same environment on the same task definition, and Sidekiq's
# exports and backfills are allowed to run long.
module WebStatementTimeout
  mattr_accessor :milliseconds

  def self.configure(milliseconds:, server:)
    self.milliseconds = server && milliseconds.to_i.positive? ? milliseconds.to_i : nil
  end

  module Adapter
    private

    def configure_connection
      super
      internal_execute("SET statement_timeout = #{WebStatementTimeout.milliseconds}", "SCHEMA") if WebStatementTimeout.milliseconds
    end
  end
end

WebStatementTimeout.configure(milliseconds: ENV["WEB_DB_STATEMENT_TIMEOUT_MS"], server: defined?(Rails::Server))

ActiveSupport.on_load(:active_record_postgresqladapter) do
  prepend WebStatementTimeout::Adapter
end
