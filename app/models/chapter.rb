# == Schema Information
#
# Table name: chapters
#
#  id             :bigint           not null, primary key
#  content        :text
#  content_short  :text
#  display_number :string
#  position       :integer          not null
#  published_at   :datetime
#  score          :decimal(3, 1)
#  score_result   :string
#  status         :string           default("unpublished"), not null
#  summary        :text
#  title          :string           not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  novel_id       :bigint           not null
#
# Indexes
#
#  index_chapters_on_novel_id_and_id        (novel_id,id) UNIQUE
#  index_chapters_on_novel_id_and_position  (novel_id,position) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (novel_id => novels.id)
#
require "digest"

class Chapter < ApplicationRecord
  PUBLICATION_STATUSES = { "unpublished" => "未发布", "published" => "已发布" }.freeze

  belongs_to :novel
  has_many :clue_sources
  has_many :clues, -> { distinct }, through: :clue_sources

  enum :status, PUBLICATION_STATUSES.keys.index_with(&:itself), validate: true

  scope :for_novel_title, ->(title) { where(novel_id: Novel.where(title: title).select(:id)) }

  validates :title, presence: true
  validates :position, numericality: { only_integer: true, greater_than: 0 }, uniqueness: { scope: :novel_id }
  validates :content, :published_at, presence: true, if: :published?

  def manuscript_revision
    Digest::SHA256.hexdigest([ content, summary ].to_json)
  end
end
