require "spec_helper"

ENV["RAILS_ENV"] ||= "test"
abort "RSpec requires RAILS_ENV=test" unless ENV["RAILS_ENV"] == "test"

require_relative "../config/environment"
require "rspec/rails"
require "mock_redis"
require "webmock/rspec"

WebMock.disable_net_connect!
ActiveRecord::Migration.maintain_test_schema!

RSpec.configure do |config|
  config.use_transactional_fixtures = true
  config.infer_spec_type_from_file_location!
  config.include FactoryBot::Syntax::Methods

  config.before(:each, :mock_redis) do
    allow(Rails.application.config.x).to receive(:redis).and_return(MockRedis.new)
  end

  config.around(:each, :database_rewinder) do |example|
    DatabaseRewinder.init
    example.run
  ensure
    DatabaseRewinder.clean
  end
end
