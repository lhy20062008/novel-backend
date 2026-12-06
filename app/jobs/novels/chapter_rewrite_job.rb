module Novels
  class ChapterRewriteJob < ApplicationJob
    queue_as :default

    def perform(id)
      repository = Novels::SummaryRewrites.new
      task = repository.find(id)
      return unless task && task["kind"] == "imported_rewrite" && %w[queued rescoring].include?(task["status"])

      unless Novels::ChapterImport.local_database? && Novels::SummaryRewrites.local_queue?
        raise Novels::LocalCodex::Error, "重写任务需要使用本机 PostgreSQL 和 Redis。"
      end

      if task["status"] == "queued"
        task = repository.save(task.merge("status" => "running"))
        rewrite(task)
        task = repository.save(task.except("instruction", "revision").merge("status" => "rescoring"))
      end

      score = ChapterScoring.call(chapter_id: task.fetch("chapter_id"))
      repository.save(task.merge("status" => "saved", "score" => score))
    rescue LocalCodex::Error, Library::SyncError, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotFound => error
      save_failure(repository, task, error.message)
    rescue StandardError
      save_failure(repository, task, "重写任务执行中断，请查看章节当前状态。") if task
      raise
    end

    private

    def rewrite(task)
      library = Library.new
      book = library.find_book(task.fetch("book"))
      chapter = Chapter.for_novel_title(task.fetch("book")).find_by(id: task.fetch("chapter_id"), position: task.fetch("chapter"))
      raise LocalCodex::Error, "找不到小说目录或已入库章节。" unless book && chapter

      ChapterRewrite.new(library: library, book: book, chapter: chapter)
        .rewrite!(task.fetch("instruction"), revision: task.fetch("revision"))
    end

    def save_failure(repository, task, message)
      if task["status"] == "rescoring"
        return repository.save(task.merge("status" => "saved", "score_error" => message))
      end

      repository.save(task.except("instruction").merge("status" => "failed", "error" => message))
    end
  end
end
