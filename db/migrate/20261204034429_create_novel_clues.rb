class CreateNovelClues < ActiveRecord::Migration[8.1]
  def change
    create_table :clues do |t|
      t.references :novel, null: false, foreign_key: true, index: false
      t.string :kind, null: false
      t.string :predicate, null: false
      t.string :title, null: false
      t.text :description
      t.string :story_time_label
      t.string :status, null: false, default: "unverified"
      t.timestamps

      t.index %i[novel_id id], unique: true
      t.index %i[novel_id predicate]
      t.check_constraint "kind IN ('event', 'character_relationship', 'character_element_relationship')",
        name: "clues_kind_check"
      t.check_constraint "status IN ('unverified', 'confirmed', 'refuted')", name: "clues_status_check"
    end

    create_table :clue_participants do |t|
      t.bigint :novel_id, null: false
      t.references :clue, null: false
      t.references :character
      t.references :novel_element
      t.string :role, null: false
      t.integer :age_at_event
      t.timestamps

      t.check_constraint "(character_id IS NOT NULL) <> (novel_element_id IS NOT NULL)",
        name: "clue_participants_exactly_one_entity"
      t.check_constraint "age_at_event IS NULL OR (character_id IS NOT NULL AND age_at_event >= 0)",
        name: "clue_participants_character_age_check"
    end

    create_table :clue_sources do |t|
      t.bigint :novel_id, null: false
      t.references :clue, null: false
      t.references :chapter, null: false
      t.string :kind, null: false
      t.text :excerpt
      t.string :locator
      t.timestamps

      t.check_constraint "kind IN ('mention', 'confirmation', 'refutation')", name: "clue_sources_kind_check"
    end

    add_foreign_key :clue_participants, :clues, column: %i[novel_id clue_id],
      primary_key: %i[novel_id id], on_delete: :cascade
    add_foreign_key :clue_sources, :clues, column: %i[novel_id clue_id],
      primary_key: %i[novel_id id], on_delete: :cascade
    add_foreign_key :clue_participants, :characters, column: %i[novel_id character_id],
      primary_key: %i[novel_id id], on_delete: :restrict
    add_foreign_key :clue_participants, :novel_elements, column: %i[novel_id novel_element_id],
      primary_key: %i[novel_id id], on_delete: :restrict
    add_foreign_key :clue_sources, :chapters, column: %i[novel_id chapter_id],
      primary_key: %i[novel_id id], on_delete: :restrict
  end
end
