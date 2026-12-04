# == Schema Information
#
# Table name: clues
#
#  id               :bigint           not null, primary key
#  description      :text
#  kind             :string           not null
#  predicate        :string           not null
#  status           :string           default("unverified"), not null
#  story_time_label :string
#  title            :string           not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  novel_id         :bigint           not null
#
# Indexes
#
#  index_clues_on_novel_id_and_id         (novel_id,id) UNIQUE
#  index_clues_on_novel_id_and_predicate  (novel_id,predicate)
#
# Foreign Keys
#
#  fk_rails_...  (novel_id => novels.id)
#
class Clue < ApplicationRecord
  belongs_to :novel

  has_many :clue_participants
  has_many :clue_sources
  has_many :characters, -> { distinct }, through: :clue_participants
  has_many :novel_elements, -> { distinct }, through: :clue_participants
  has_many :chapters, -> { distinct }, through: :clue_sources

  enum :kind, %w[event character_relationship character_element_relationship].index_with(&:itself),
    validate: true
  enum :status, %w[unverified confirmed refuted].index_with(&:itself), validate: true

  validates :predicate, :title, presence: true
end
