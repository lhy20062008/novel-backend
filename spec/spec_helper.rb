require "simplecov"
require "simplecov-json"

SimpleCov.formatters = [
  SimpleCov::Formatter::HTMLFormatter,
  SimpleCov::Formatter::JSONFormatter
]
SimpleCov.start "rails"

RSpec.configure do |config|
  config.order = :random
  Kernel.srand config.seed
end
