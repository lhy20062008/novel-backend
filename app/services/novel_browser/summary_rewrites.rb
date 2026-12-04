require "digest"
require "fileutils"
require "json"
require "securerandom"
require "tempfile"
require "uri"

module NovelBrowser
  class SummaryRewrites
    ID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

    def self.local_queue?
      redis = URI.parse(Rails.application.config.x.redis_url)
      redis.scheme == "redis" && %w[127.0.0.1 localhost ::1].include?(redis.hostname)
    rescue URI::InvalidURIError
      false
    end

    def initialize(directory: Rails.root.join("tmp", "novel-browser", "rewrites"))
      @directory = directory
    end

    def create(book:, chapter:, **details)
      save(details.stringify_keys.merge("id" => SecureRandom.uuid, "book" => book,
        "chapter" => chapter, "status" => "queued"))
    end

    def find(id)
      return unless ID.match?(id.to_s)

      JSON.parse(@directory.join("#{id}.json").read)
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    def save(task)
      FileUtils.mkdir_p(@directory, mode: 0o700)
      Tempfile.create(".rewrite-", @directory.to_s) do |file|
        file.write(JSON.generate(task))
        file.close
        File.rename(file.path, @directory.join("#{task.fetch('id')}.json"))
      end
      task
    end

    def with_summary_batch_lock(book)
      FileUtils.mkdir_p(@directory, mode: 0o700)
      key = Digest::SHA256.hexdigest(book)
      File.open(@directory.join("summary-batch-#{key}.lock"), File::CREAT | File::WRONLY, 0o600) do |file|
        raise IOError, "Unable to lock summary batch" unless file.flock(File::LOCK_EX)
        yield
      end
    end
  end
end
