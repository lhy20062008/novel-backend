# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_05_000001) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "authors", force: :cascade do |t|
    t.string "name", null: false
    t.text "bio"
    t.string "avatar"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "chapters", force: :cascade do |t|
    t.bigint "novel_id", null: false
    t.integer "position", null: false
    t.string "display_number"
    t.string "title", null: false
    t.text "content"
    t.text "summary"
    t.text "content_short"
    t.string "status", default: "unpublished", null: false
    t.datetime "published_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "score", precision: 3, scale: 1
    t.string "score_result"
    t.index ["novel_id", "id"], name: "index_chapters_on_novel_id_and_id", unique: true
    t.index ["novel_id", "position"], name: "index_chapters_on_novel_id_and_position", unique: true
    t.check_constraint "\"position\" > 0", name: "chapters_position_positive"
    t.check_constraint "score >= 0::numeric AND score <= 10::numeric", name: "chapters_score_range"
    t.check_constraint "status::text <> 'published'::text OR published_at IS NOT NULL AND content IS NOT NULL AND content ~ '[^[:space:]]'::text", name: "chapters_published_fields_check"
    t.check_constraint "status::text = ANY (ARRAY['unpublished'::character varying, 'published'::character varying]::text[])", name: "chapters_status_check"
  end

  create_table "characters", force: :cascade do |t|
    t.bigint "novel_id", null: false
    t.string "name", null: false
    t.text "description"
    t.bigint "first_appearance_chapter_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["novel_id", "first_appearance_chapter_id"], name: "index_characters_on_first_appearance"
    t.index ["novel_id", "id"], name: "index_characters_on_novel_id_and_id", unique: true
    t.index ["novel_id", "name"], name: "index_characters_on_novel_id_and_name"
  end

  create_table "clue_participants", force: :cascade do |t|
    t.bigint "novel_id", null: false
    t.bigint "clue_id", null: false
    t.bigint "character_id"
    t.bigint "novel_element_id"
    t.string "role", null: false
    t.integer "age_at_event"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["character_id"], name: "index_clue_participants_on_character_id"
    t.index ["clue_id"], name: "index_clue_participants_on_clue_id"
    t.index ["novel_element_id"], name: "index_clue_participants_on_novel_element_id"
    t.check_constraint "(character_id IS NOT NULL) <> (novel_element_id IS NOT NULL)", name: "clue_participants_exactly_one_entity"
    t.check_constraint "age_at_event IS NULL OR character_id IS NOT NULL AND age_at_event >= 0", name: "clue_participants_character_age_check"
  end

  create_table "clue_sources", force: :cascade do |t|
    t.bigint "novel_id", null: false
    t.bigint "clue_id", null: false
    t.bigint "chapter_id", null: false
    t.string "kind", null: false
    t.text "excerpt"
    t.string "locator"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["chapter_id"], name: "index_clue_sources_on_chapter_id"
    t.index ["clue_id"], name: "index_clue_sources_on_clue_id"
    t.check_constraint "kind::text = ANY (ARRAY['mention'::character varying, 'confirmation'::character varying, 'refutation'::character varying]::text[])", name: "clue_sources_kind_check"
  end

  create_table "clues", force: :cascade do |t|
    t.bigint "novel_id", null: false
    t.string "kind", null: false
    t.string "predicate", null: false
    t.string "title", null: false
    t.text "description"
    t.string "story_time_label"
    t.string "status", default: "unverified", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["novel_id", "id"], name: "index_clues_on_novel_id_and_id", unique: true
    t.index ["novel_id", "predicate"], name: "index_clues_on_novel_id_and_predicate"
    t.check_constraint "kind::text = ANY (ARRAY['event'::character varying, 'character_relationship'::character varying, 'character_element_relationship'::character varying]::text[])", name: "clues_kind_check"
    t.check_constraint "status::text = ANY (ARRAY['unverified'::character varying, 'confirmed'::character varying, 'refuted'::character varying]::text[])", name: "clues_status_check"
  end

  create_table "novel_elements", force: :cascade do |t|
    t.bigint "novel_id", null: false
    t.string "name", null: false
    t.string "kind", null: false
    t.text "description"
    t.bigint "first_appearance_chapter_id"
    t.jsonb "properties", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["novel_id", "first_appearance_chapter_id"], name: "index_novel_elements_on_first_appearance"
    t.index ["novel_id", "id"], name: "index_novel_elements_on_novel_id_and_id", unique: true
    t.index ["novel_id", "kind"], name: "index_novel_elements_on_novel_id_and_kind"
    t.index ["novel_id", "name"], name: "index_novel_elements_on_novel_id_and_name"
    t.check_constraint "jsonb_typeof(properties) = 'object'::text", name: "novel_elements_properties_object"
  end

  create_table "novel_writing_audit_logs", force: :cascade do |t|
    t.bigint "novel_writing_task_id", null: false
    t.string "event", null: false
    t.string "phase", null: false
    t.integer "position"
    t.jsonb "details", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["novel_writing_task_id"], name: "index_novel_writing_audit_logs_on_novel_writing_task_id"
  end

  create_table "novel_writing_tasks", force: :cascade do |t|
    t.bigint "novel_id", null: false
    t.string "status", default: "pending", null: false
    t.string "phase", default: "summary", null: false
    t.integer "chapter_count", default: 5, null: false
    t.integer "start_position", null: false
    t.text "prompt", default: "", null: false
    t.jsonb "progress", default: {}, null: false
    t.datetime "started_at"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["novel_id"], name: "index_novel_writing_tasks_on_active_novel", unique: true, where: "((status)::text = ANY ((ARRAY['pending'::character varying, 'inprogress'::character varying])::text[]))"
    t.index ["novel_id"], name: "index_novel_writing_tasks_on_novel_id"
    t.check_constraint "chapter_count >= 1 AND chapter_count <= 20 AND start_position > 0 AND (start_position + chapter_count - 1) <= 9999", name: "novel_writing_tasks_chapter_range_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying, 'inprogress'::character varying, 'finished'::character varying, 'failed'::character varying]::text[])", name: "novel_writing_tasks_status_check"
  end

  create_table "novels", force: :cascade do |t|
    t.bigint "author_id", null: false
    t.string "title", null: false
    t.text "synopsis"
    t.string "cover"
    t.string "serialization_status", default: "ongoing", null: false
    t.string "publication_status", default: "draft", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id"], name: "index_novels_on_author_id"
    t.index ["title"], name: "index_novels_on_title", unique: true
    t.check_constraint "publication_status::text = ANY (ARRAY['draft'::character varying, 'published'::character varying, 'archived'::character varying]::text[])", name: "novels_publication_status_check"
    t.check_constraint "serialization_status::text = ANY (ARRAY['ongoing'::character varying, 'completed'::character varying, 'hiatus'::character varying, 'discontinued'::character varying]::text[])", name: "novels_serialization_status_check"
  end

  create_table "versions", force: :cascade do |t|
    t.string "whodunnit"
    t.datetime "created_at"
    t.bigint "item_id", null: false
    t.string "item_type", null: false
    t.string "event", null: false
    t.text "object"
    t.index ["item_type", "item_id"], name: "index_versions_on_item_type_and_item_id"
  end

  add_foreign_key "chapters", "novels"
  add_foreign_key "characters", "chapters", column: ["novel_id", "first_appearance_chapter_id"], primary_key: ["novel_id", "id"], on_delete: :restrict
  add_foreign_key "characters", "novels"
  add_foreign_key "clue_participants", "characters", column: ["novel_id", "character_id"], primary_key: ["novel_id", "id"], on_delete: :restrict
  add_foreign_key "clue_participants", "clues", column: ["novel_id", "clue_id"], primary_key: ["novel_id", "id"], on_delete: :cascade
  add_foreign_key "clue_participants", "novel_elements", column: ["novel_id", "novel_element_id"], primary_key: ["novel_id", "id"], on_delete: :restrict
  add_foreign_key "clue_sources", "chapters", column: ["novel_id", "chapter_id"], primary_key: ["novel_id", "id"], on_delete: :restrict
  add_foreign_key "clue_sources", "clues", column: ["novel_id", "clue_id"], primary_key: ["novel_id", "id"], on_delete: :cascade
  add_foreign_key "clues", "novels"
  add_foreign_key "novel_elements", "chapters", column: ["novel_id", "first_appearance_chapter_id"], primary_key: ["novel_id", "id"], on_delete: :restrict
  add_foreign_key "novel_elements", "novels"
  add_foreign_key "novel_writing_audit_logs", "novel_writing_tasks"
  add_foreign_key "novel_writing_tasks", "novels"
  add_foreign_key "novels", "authors", on_delete: :restrict
end
