require 'spec_helper'
ENV['RAILS_ENV'] = 'test'
ENV['ALLOW_TEST_AUTH_MIDDLEWARE'] = '1'
require_relative '../config/environment'
abort("The Rails environment is running in production mode!") if Rails.env.production?
require 'rspec/rails'
require 'webmock/rspec'
require 'shoulda/matchers'

# Require support files
Rails.root.glob('spec/support/**/*.rb').sort_by(&:to_s).each { |f| require f }

begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

RSpec.configure do |config|
  config.fixture_paths = [ Rails.root.join('spec/fixtures') ]
  config.use_transactional_fixtures = true
  config.infer_spec_type_from_file_location!
  config.filter_rails_from_backtrace!

  # FactoryBot
  config.include FactoryBot::Syntax::Methods

  # Include time helpers for freeze_time
  config.include ActiveSupport::Testing::TimeHelpers

  # ActionMailbox inbound-email helpers (receive_inbound_email_from_source, etc.)
  config.include ActionMailbox::TestHelper, type: :mailbox

  # Active Storage requires url_options to generate URLs for Disk service
  config.before(:each, type: :request) do
    ActiveStorage::Current.url_options = { host: 'http://www.example.com' }
  end
end

# Shoulda Matchers
Shoulda::Matchers.configure do |config|
  config.integrate do |with|
    with.test_framework :rspec
    with.library :rails
  end
end
