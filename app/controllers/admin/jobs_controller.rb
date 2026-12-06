module Admin
  class JobsController < BaseController
    JOBS = {
      Novels::ChapterRewriteJob => {
        parameters: [ "id（必填），已入库章节重写任务的 UUID。" ],
        description: "重写已入库章节，复核通过后更新数据库和本地稿件，并重新评分。"
      },
      Novels::ContentGenerationJob => {
        parameters: [ "id（必填），单章正文生成任务的 UUID。" ],
        description: "根据单章摘要生成本地正文草稿，等待作者审核。"
      },
      Novels::ManuscriptRewriteJob => {
        parameters: [ "id（必填），稿件改写任务的 UUID。" ],
        description: "为未入库章节的摘要或正文生成候选稿，等待作者应用。"
      },
      Novels::ScheduledWritingJob => {
        parameters: [ "无需 Job 参数。由 Sidekiq 的 NOVEL_SCHEDULED_WRITING_BOOK_IDS 指定小说 ID，多个 ID 用逗号分隔。" ],
        description: "每 30 分钟检查一次。跳过已有待执行或运行中写作任务的小说，为每本空闲小说提交 #{Novels::ScheduledWritingJob::CHAPTER_COUNT} 章。"
      },
      Novels::WritingJob => {
        parameters: [ "task_id（必填），已创建的 NovelWritingTask 记录的数据库 ID。" ],
        description: "自动生成并审核摘要与正文，完成整体复核后批量入库。"
      }
    }.freeze

    def index
      @jobs = JOBS
    end
  end
end
