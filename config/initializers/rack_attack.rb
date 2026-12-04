Rack::Attack.cache.store = if Rails.env.production?
  ActiveSupport::Cache::RedisCacheStore.new(url: Rails.application.config.x.redis_url)
else
  ActiveSupport::Cache::MemoryStore.new
end

Rack::Attack.throttle("requests/ip", limit: 300, period: 1.minute) do |request|
  request.ip unless request.path == "/up"
end
