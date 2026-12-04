class NovelWritingTask < ApplicationRecord
  MAX_CHAPTERS = 10
  DEFAULT_CHAPTERS = 5

  belongs_to :novel
  has_many :audit_logs, class_name: "NovelWritingAuditLog", inverse_of: :novel_writing_task

  enum :status, %w[pending inprogress finished failed].index_with(&:itself), validate: true
  enum :phase, %w[summary content final_review importing].index_with(&:itself), prefix: true, validate: true
  scope :active, -> { where(status: %w[pending inprogress]) }

  validates :chapter_count, inclusion: { in: 1..MAX_CHAPTERS }, if: -> { new_record? || will_save_change_to_chapter_count? }
  validates :start_position, inclusion: { in: 1..9_999 }
  validates :prompt, length: { maximum: 2_000 }

  def checkpoints
    progress.fetch("chapters", {})
  end

  def target_positions
    progress.fetch("target_positions") { (start_position...(start_position + chapter_count)).to_a }
  end

  def audit!(event, position: nil, details: {})
    audit_logs.create!(event: event, phase: phase, position: position, details: details)
  end
end
