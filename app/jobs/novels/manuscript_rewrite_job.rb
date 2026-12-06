module Novels
  class ManuscriptRewriteJob < ApplicationJob
    queue_as :default

    def perform(id)
      repository = Novels::SummaryRewrites.new
      task = repository.find(id)
      return unless task && task["kind"].nil? && task["status"] == "queued"

      Novels::ChapterImport.ensure_unimported!(task.fetch("book"), task.fetch("chapter"))
      repository.save(task.merge("status" => "running"))
      candidate = Novels::LocalCodex.new.rewrite(version: task.fetch("version", "summary"), instruction: task.fetch("instruction"),
        context: task.fetch("context"), text: task.fetch("original"))
      repository.save(task.except("context", "instruction").merge("status" => "ready", "candidate" => candidate))
    rescue Novels::LocalCodex::Error, Novels::ChapterImport::AlreadyImported => error
      repository.save(task.except("original", "context", "instruction").merge("status" => "failed", "error" => error.message))
    end
  end
end
