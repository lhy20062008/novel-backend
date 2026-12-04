# == Schema Information
#
# Table name: characters
#
#  id                          :bigint           not null, primary key
#  description                 :text
#  name                        :string           not null
#  created_at                  :datetime         not null
#  updated_at                  :datetime         not null
#  first_appearance_chapter_id :bigint
#  novel_id                    :bigint           not null
#
# Indexes
#
#  index_characters_on_first_appearance   (novel_id,first_appearance_chapter_id)
#  index_characters_on_novel_id_and_id    (novel_id,id) UNIQUE
#  index_characters_on_novel_id_and_name  (novel_id,name)
#
# Foreign Keys
#
#  fk_rails_...  ([novel_id, first_appearance_chapter_id] => chapters[novel_id, id]) ON DELETE => restrict
#  fk_rails_...  (novel_id => novels.id)
#
class Character < ApplicationRecord
  belongs_to :novel
  belongs_to :first_appearance_chapter, class_name: "Chapter", optional: true

  has_many :clue_participants
  has_many :clues, -> { distinct }, through: :clue_participants

  validates :name, presence: true
end
