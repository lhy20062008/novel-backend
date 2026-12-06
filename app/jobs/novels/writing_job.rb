module Novels
  class WritingJob < ApplicationJob
    queue_as :default

    def perform(task_id)
      return unless NovelWritingTask.local_services?

      task = NovelWritingTask.find_by(id: task_id)
      return unless task

      Novels::SummaryRewrites.new.with_writing_lock(task.novel.title) do
        task.reload
        Novels::AutomaticWriting.new(task).run if task.pending? || task.inprogress?
      end
    end
  end
end
