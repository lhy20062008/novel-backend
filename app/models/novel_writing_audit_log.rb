class NovelWritingAuditLog < ApplicationRecord
  belongs_to :novel_writing_task, inverse_of: :audit_logs
end
