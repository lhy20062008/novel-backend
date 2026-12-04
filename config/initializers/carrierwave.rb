CarrierWave.configure do |config|
  config.storage = :file
  config.root = Rails.root.join(Rails.env.test? ? "tmp/uploads" : "public")
  config.cache_dir = Rails.root.join("tmp/carrierwave-cache").to_s
  config.enable_processing = false if Rails.env.test?
end
