class NovelManuscriptRewriteJob < ApplicationJob
  queue_as :default

  def perform(id)
    repository = NovelBrowser::SummaryRewrites.new
    task = repository.find(id)
    return unless task && task["kind"].nil? && task["status"] == "queued"

    NovelBrowser::ChapterImport.ensure_unimported!(task.fetch("book"), task.fetch("chapter"))
    repository.save(task.merge("status" => "running"))
    candidate = NovelBrowser::LocalCodex.new.rewrite(version: task.fetch("version", "summary"), instruction: task.fetch("instruction"),
      context: task.fetch("context"), text: task.fetch("original"))
    repository.save(task.except("context", "instruction").merge("status" => "ready", "candidate" => candidate))
  rescue NovelBrowser::LocalCodex::Error, NovelBrowser::ChapterImport::AlreadyImported => error
    repository.save(task.except("original", "context", "instruction").merge("status" => "failed", "error" => error.message))
  end
end
