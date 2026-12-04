# == Schema Information
#
# Table name: novel_elements
#
#  id                          :bigint           not null, primary key
#  description                 :text
#  kind                        :string           not null
#  name                        :string           not null
#  properties                  :jsonb            not null
#  created_at                  :datetime         not null
#  updated_at                  :datetime         not null
#  first_appearance_chapter_id :bigint
#  novel_id                    :bigint           not null
#
# Indexes
#
#  index_novel_elements_on_first_appearance   (novel_id,first_appearance_chapter_id)
#  index_novel_elements_on_novel_id_and_id    (novel_id,id) UNIQUE
#  index_novel_elements_on_novel_id_and_kind  (novel_id,kind)
#  index_novel_elements_on_novel_id_and_name  (novel_id,name)
#
# Foreign Keys
#
#  fk_rails_...  ([novel_id, first_appearance_chapter_id] => chapters[novel_id, id]) ON DELETE => restrict
#  fk_rails_...  (novel_id => novels.id)
#
class NovelElement < ApplicationRecord
  belongs_to :novel
  belongs_to :first_appearance_chapter, class_name: "Chapter", optional: true

  has_many :clue_participants
  has_many :clues, -> { distinct }, through: :clue_participants

  validates :name, :kind, presence: true
  validate :properties_must_be_an_object

  private

  def properties_must_be_an_object
    errors.add(:properties, "must be a JSON object") unless properties.is_a?(Hash)
  end
end
