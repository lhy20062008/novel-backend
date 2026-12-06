class CreateNovelCatalog < ActiveRecord::Migration[8.1]
  def change
    create_table :authors do |t|
      t.string :name, null: false
      t.text :bio
      t.string :avatar
      t.timestamps
    end

    create_table :novels do |t|
      t.references :author, null: false, foreign_key: { on_delete: :restrict }
      t.string :title, null: false
      t.text :synopsis
      t.string :cover
      t.string :serialization_status, null: false, default: "ongoing"
      t.string :publication_status, null: false, default: "draft"
      t.timestamps

      t.index :title, unique: true
      t.check_constraint "serialization_status IN ('ongoing', 'completed', 'hiatus', 'discontinued')",
        name: "novels_serialization_status_check"
      t.check_constraint "publication_status IN ('draft', 'published', 'archived')",
        name: "novels_publication_status_check"
    end

    create_table :chapters do |t|
      t.references :novel, null: false, foreign_key: true, index: false
      t.integer :position, null: false
      t.string :display_number
      t.string :title, null: false
      t.text :content
      t.text :summary
      t.text :content_short
      t.string :status, null: false, default: "draft"
      t.datetime :published_at
      t.timestamps
      t.decimal :score, precision: 3, scale: 1
      t.string :score_result

      t.index %i[novel_id position], unique: true
      t.index %i[novel_id id], unique: true
      t.check_constraint "position > 0", name: "chapters_position_positive"
      t.check_constraint "score BETWEEN 0 AND 10", name: "chapters_score_range"
      t.check_constraint "status IN ('draft', 'published', 'withdrawn')", name: "chapters_status_check"
      t.check_constraint "status <> 'published' OR (published_at IS NOT NULL AND content IS NOT NULL AND content ~ '[^[:space:]]')",
        name: "chapters_published_fields_check"
    end
  end
end
