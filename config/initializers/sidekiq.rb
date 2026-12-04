redis_options = { url: Rails.application.config.x.redis_url }

Sidekiq.configure_client do |config|
  config.redis = redis_options
end

Sidekiq.configure_server do |config|
  config.redis = redis_options
end
