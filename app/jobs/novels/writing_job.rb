require "set"

module Novels
  class WritingJob < ApplicationJob
    queue_as :default

    def self.start!(book_name:, count: NovelWritingTask::DEFAULT_CHAPTERS, prompt: "")
      ensure_local!
      library = Novels::Library.new
      book = library.find_book(book_name)
      unless book && library.read(book.documents["outline"]).present?
        raise Novels::LocalCodex::Error, "自动写作需要可读的大纲。"
      end

      task = Novel.transaction do
        novel = Novel.find_or_create_by!(title: book.name) { |record| record.author = Author.find_or_create_by!(name: "佚名") }
        novel.with_lock do
          if novel.novel_writing_tasks.active.exists?
            raise Novels::LocalCodex::Error, "这部小说已有待执行或正在执行的任务。"
          end

          unless count.is_a?(Integer) && count.between?(1, NovelWritingTask::MAX_CHAPTERS)
            raise Novels::LocalCodex::Error, "章数须为 1–#{NovelWritingTask::MAX_CHAPTERS}，且最大章号不能超过 9999。"
          end
          targets = book.writing_positions(novel.chapters.pluck(:position).to_set, limit: count)
          if targets.size != count
            raise Novels::LocalCodex::Error, "到第 9999 章为止，没有足够的未入库章号。"
          end

          novel.novel_writing_tasks.create!(chapter_count: count, start_position: targets.first, prompt: prompt,
            progress: { target_positions: targets }).tap do |created|
            created.audit!("queued", details: { positions: targets, model: "novel-qwen" })
          end
        end
      end
      enqueue_task!(task)
    rescue ActiveRecord::RecordNotUnique
      raise Novels::LocalCodex::Error, "提交发生冲突，请刷新后重试。"
    end

    def self.resume!(task)
      ensure_local!
      task.novel.with_lock do
        task.reload
        unless task.failed? && !task.novel.novel_writing_tasks.active.exists?
          raise Novels::LocalCodex::Error, "此任务目前无法继续，请检查是否有其他任务在运行。"
        end

        task.update!(status: :pending, finished_at: nil)
        task.audit!("resumed")
      end
      enqueue_task!(task)
    end

    def self.ensure_local!
      return if Novels::ChapterImport.local_database? && Novels::SummaryRewrites.local_queue?

      raise Novels::LocalCodex::Error, "自动写作需要使用本机 PostgreSQL 和 Redis。"
    end

    def self.enqueue_task!(task)
      raise ActiveJob::EnqueueError unless perform_later(task.id)

      task
    rescue ActiveJob::EnqueueError, RedisClient::Error
      task.with_lock do
        if task.pending?
          task.update!(status: :failed, finished_at: Time.current)
          task.audit!("enqueue_failed")
        end
      end
      raise Novels::LocalCodex::Error, "提交任务失败，请检查本机 Redis 后继续。"
    end
    private_class_method :ensure_local!, :enqueue_task!

    def perform(id)
      return unless Novels::ChapterImport.local_database? && Novels::SummaryRewrites.local_queue?

      task = NovelWritingTask.find_by(id: id)
      return unless task

      Novels::SummaryRewrites.new.with_writing_lock(task.novel.title) do
        task.reload
        Novels::AutomaticWriting.new(task).run if task.pending? || task.inprogress?
      end
    end
  end
end
