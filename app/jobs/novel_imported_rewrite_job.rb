class NovelImportedRewriteJob < ApplicationJob
  queue_as :default

  def perform(id)
    repository = NovelBrowser::SummaryRewrites.new
    task = repository.find(id)
    return unless task && task["kind"] == "imported_rewrite" && %w[queued score_queued].include?(task["status"])

    unless NovelBrowser::ChapterImport.local_database? && NovelBrowser::SummaryRewrites.local_queue?
      raise NovelBrowser::LocalCodex::Error, "重写任务需要使用本机 PostgreSQL 和 Redis。"
    end

    library = NovelBrowser::Library.new
    book = library.find_book(task.fetch("book"))
    chapter = Chapter.for_novel_title(task.fetch("book")).find_by(id: task.fetch("chapter_id"), position: task.fetch("chapter"))
    raise NovelBrowser::LocalCodex::Error, "找不到小说目录或已入库章节。" unless book && chapter

    rewrite = NovelBrowser::ImportedRewrite.new(library: library, book: book, chapter: chapter)
    if task["status"] == "queued"
      task = repository.save(task.merge("status" => "running"))
      revision = rewrite.rewrite!(task.fetch("instruction"), revision: task.fetch("revision"))
      task = task.except("instruction", "revision").merge("written_revision" => revision)
    end

    task = repository.save(task.except("error").merge("status" => "scoring"))
    score = rewrite.rescore!(revision: task.fetch("written_revision"))
    repository.save(task.merge("status" => "saved", "score" => score))
  rescue NovelBrowser::LocalCodex::Error, NovelBrowser::Library::SyncError, ActiveRecord::RecordInvalid => error
    save_failure(repository, task, error.message)
  rescue StandardError
    save_failure(repository, task, "重写任务执行中断，请查看章节当前状态。") if task
    raise
  end

  private

  def save_failure(repository, task, message)
    status = task.key?("written_revision") ? "score_failed" : "failed"
    repository.save(task.except("instruction").merge("status" => status, "error" => message))
  end
end
