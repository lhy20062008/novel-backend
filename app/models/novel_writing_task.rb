require "set"

class NovelWritingTask < ApplicationRecord
  MAX_CHAPTERS = 10
  DEFAULT_CHAPTERS = 5

  belongs_to :novel
  has_many :audit_logs, class_name: "NovelWritingAuditLog", inverse_of: :novel_writing_task

  enum :status, %w[pending inprogress finished failed].index_with(&:itself), validate: true
  enum :phase, %w[summary content final_review importing scoring].index_with(&:itself), prefix: true, validate: true
  scope :active, -> { where(status: %w[pending inprogress]) }

  validates :chapter_count, inclusion: { in: 1..MAX_CHAPTERS }, if: -> { new_record? || will_save_change_to_chapter_count? }
  validates :start_position, inclusion: { in: 1..9_999 }
  validates :prompt, length: { maximum: 2_000 }

  def self.local_services?
    Novels::ChapterImport.local_database? && Novels::SummaryRewrites.local_queue?
  end

  def self.start!(book_name:, count: DEFAULT_CHAPTERS, prompt: "")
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

        unless count.is_a?(Integer) && count.between?(1, MAX_CHAPTERS)
          raise Novels::LocalCodex::Error, "章数须为 1–#{MAX_CHAPTERS}，且最大章号不能超过 9999。"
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
    return if local_services?

    raise Novels::LocalCodex::Error, "自动写作需要使用本机 PostgreSQL 和 Redis。"
  end

  def self.enqueue_task!(task)
    raise ActiveJob::EnqueueError unless Novels::WritingJob.perform_later(task.id)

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

  def checkpoints
    progress.fetch("chapters", {})
  end

  def target_positions
    progress.fetch("target_positions") { (start_position...(start_position + chapter_count)).to_a }
  end

  def audit!(event, position: nil, details: {})
    audit_logs.create!(event: event, phase: phase, position: position, details: details)
  end
end
