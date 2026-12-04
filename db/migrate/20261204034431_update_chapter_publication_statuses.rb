class UpdateChapterPublicationStatuses < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :chapters, name: "chapters_status_check"
    execute "UPDATE chapters SET status = 'unpublished' WHERE status IN ('draft', 'withdrawn')"
    change_column_default :chapters, :status, from: "draft", to: "unpublished"
    add_check_constraint :chapters, "status IN ('unpublished', 'published')", name: "chapters_status_check"
  end

  def down
    remove_check_constraint :chapters, name: "chapters_status_check"
    # Both legacy states now share one value, so roll back to the old default.
    execute "UPDATE chapters SET status = 'draft' WHERE status = 'unpublished'"
    change_column_default :chapters, :status, from: "unpublished", to: "draft"
    add_check_constraint :chapters, "status IN ('draft', 'published', 'withdrawn')", name: "chapters_status_check"
  end
end
