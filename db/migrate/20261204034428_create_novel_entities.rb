class CreateNovelEntities < ActiveRecord::Migration[8.1]
  def change
    create_table :characters do |t|
      t.references :novel, null: false, foreign_key: true, index: false
      t.string :name, null: false
      t.text :description
      t.bigint :first_appearance_chapter_id
      t.timestamps

      t.index %i[novel_id id], unique: true
      t.index %i[novel_id name]
      t.index %i[novel_id first_appearance_chapter_id], name: "index_characters_on_first_appearance"
    end

    create_table :novel_elements do |t|
      t.references :novel, null: false, foreign_key: true, index: false
      t.string :name, null: false
      t.string :kind, null: false
      t.text :description
      t.bigint :first_appearance_chapter_id
      t.jsonb :properties, default: {}, null: false
      t.timestamps

      t.index %i[novel_id id], unique: true
      t.index %i[novel_id name]
      t.index %i[novel_id kind]
      t.index %i[novel_id first_appearance_chapter_id], name: "index_novel_elements_on_first_appearance"
      t.check_constraint "jsonb_typeof(properties) = 'object'", name: "novel_elements_properties_object"
    end

    add_foreign_key :characters, :chapters, column: %i[novel_id first_appearance_chapter_id],
      primary_key: %i[novel_id id], on_delete: :restrict
    add_foreign_key :novel_elements, :chapters, column: %i[novel_id first_appearance_chapter_id],
      primary_key: %i[novel_id id], on_delete: :restrict
  end
end
