class ChangeNovelWritingTaskDefaultChapterCount < ActiveRecord::Migration[8.1]
  def change
    change_column_default :novel_writing_tasks, :chapter_count, from: 20, to: 5
  end
end
