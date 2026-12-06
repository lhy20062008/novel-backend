module Admin
  class JobsController < BaseController
    JOBS = {
      Novels::ChapterRewriteJob => {
        parameters: [ "id（必填），已入库章节重写任务的 UUID。" ],
        description: "重写已入库章节，复核通过后更新数据库和本地的正文、摘要。"
      },
      Novels::ContentGenerationJob => {
        parameters: [ "id（必填），单章正文生成任务的 UUID。" ],
        description: "根据单章摘要生成本地正文草稿，等待作者审核。"
      },
      Novels::ManuscriptRewriteJob => {
        parameters: [ "id（必填），稿件改写任务的 UUID。" ],
        description: "为未入库章节的摘要或正文生成候选稿，等待作者应用。"
      },
      Novels::WritingJob => {
        parameters: [
          "perform 的 id（必填），NovelWritingTask 记录的数据库 ID。",
          "start! 的 book_name（必填），小说目录名。",
          "start! 的 count（选填），默认 #{NovelWritingTask::DEFAULT_CHAPTERS} 章，最多 #{NovelWritingTask::MAX_CHAPTERS} 章。",
          "start! 的 prompt（选填），补充写作提示。"
        ],
        description: "自动生成并审核摘要与正文，完成整体复核后批量入库。"
      }
    }.freeze

    def index
      @jobs = JOBS
    end
  end
end
