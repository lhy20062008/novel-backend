module Novels
  class ScheduledWritingJob < ApplicationJob
    CHAPTER_COUNT = 2
    queue_as :default

    def perform
      ids = configured_novel_ids
      return if ids.empty? || !NovelWritingTask.local_services?

      novels = Novel.where(id: ids).index_by(&:id)
      ids.each { |id| schedule_novel(id, novels[id]) }
    end

    private

    def configured_novel_ids
      ENV.fetch("NOVEL_SCHEDULED_WRITING_BOOK_IDS", "").split(",").map(&:strip).reject(&:empty?).filter_map do |value|
        id = value.to_i
        next id if id.positive? && value.match?(/\A[0-9]+\z/)

        logger.warn("Scheduled writing skipped invalid novel ID #{value.inspect}")
        nil
      end.uniq
    end

    def schedule_novel(id, novel)
      unless novel
        logger.warn("Scheduled writing skipped missing novel ID #{id}")
        return
      end
      return if novel.novel_writing_tasks.active.exists?

      NovelWritingTask.start!(book_name: novel.title, count: CHAPTER_COUNT)
    rescue LocalCodex::Error, ActiveRecord::RecordInvalid => error
      logger.warn("Scheduled writing could not start for novel ID #{id}: #{error.message}")
    end
  end
end
