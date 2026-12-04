class CreateNovelWritingTasks < ActiveRecord::Migration[8.1]
  def change
    create_table :novel_writing_tasks do |t|
      t.references :novel, null: false, foreign_key: true
      t.string :status, null: false, default: "pending"
      t.string :phase, null: false, default: "summary"
      t.integer :chapter_count, null: false, default: 20
      t.integer :start_position, null: false
      t.text :prompt, null: false, default: ""
      t.jsonb :progress, null: false, default: {}
      t.datetime :started_at
      t.datetime :finished_at
      t.timestamps

      t.index :novel_id, unique: true, where: "status IN ('pending', 'inprogress')", name: "index_novel_writing_tasks_on_active_novel"
      t.check_constraint "status IN ('pending', 'inprogress', 'finished', 'failed')", name: "novel_writing_tasks_status_check"
      t.check_constraint "chapter_count BETWEEN 1 AND 20 AND start_position > 0 AND start_position + chapter_count - 1 <= 9999",
        name: "novel_writing_tasks_chapter_range_check"
    end

    create_table :novel_writing_audit_logs do |t|
      t.references :novel_writing_task, null: false, foreign_key: true
      t.string :event, null: false
      t.string :phase, null: false
      t.integer :position
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false
    end
  end
end
