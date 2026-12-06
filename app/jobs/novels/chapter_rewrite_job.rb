module Novels
  class ChapterRewriteJob < ApplicationJob
    queue_as :default

    def perform(id)
      repository = Novels::SummaryRewrites.new
      task = repository.find(id)
      return unless task && task["kind"] == "imported_rewrite" && task["status"] == "queued"

      unless Novels::ChapterImport.local_database? && Novels::SummaryRewrites.local_queue?
        raise Novels::LocalCodex::Error, "重写任务需要使用本机 PostgreSQL 和 Redis。"
      end

      library = Novels::Library.new
      book = library.find_book(task.fetch("book"))
      chapter = Chapter.for_novel_title(task.fetch("book")).find_by(id: task.fetch("chapter_id"), position: task.fetch("chapter"))
      raise Novels::LocalCodex::Error, "找不到小说目录或已入库章节。" unless book && chapter

      task = repository.save(task.merge("status" => "running"))
      rewrite = Novels::ChapterRewrite.new(library: library, book: book, chapter: chapter)
      rewrite.rewrite!(task.fetch("instruction"), revision: task.fetch("revision"))
      repository.save(task.except("instruction", "revision").merge("status" => "saved"))
    rescue Novels::LocalCodex::Error, Novels::Library::SyncError, ActiveRecord::RecordInvalid => error
      save_failure(repository, task, error.message)
    rescue StandardError
      save_failure(repository, task, "重写任务执行中断，请查看章节当前状态。") if task
      raise
    end

    private

    def save_failure(repository, task, message)
      repository.save(task.except("instruction").merge("status" => "failed", "error" => message))
    end
  end
end
