# == Schema Information
#
# Table name: clue_participants
#
#  id               :bigint           not null, primary key
#  age_at_event     :integer
#  role             :string           not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  character_id     :bigint
#  clue_id          :bigint           not null
#  novel_element_id :bigint
#  novel_id         :bigint           not null
#
# Indexes
#
#  index_clue_participants_on_character_id      (character_id)
#  index_clue_participants_on_clue_id           (clue_id)
#  index_clue_participants_on_novel_element_id  (novel_element_id)
#
# Foreign Keys
#
#  fk_rails_...  ([novel_id, character_id] => characters[novel_id, id]) ON DELETE => restrict
#  fk_rails_...  ([novel_id, clue_id] => clues[novel_id, id]) ON DELETE => cascade
#  fk_rails_...  ([novel_id, novel_element_id] => novel_elements[novel_id, id]) ON DELETE => restrict
#
class ClueParticipant < ApplicationRecord
  belongs_to :novel
  belongs_to :clue
  belongs_to :character, optional: true
  belongs_to :novel_element, optional: true

  before_validation { self.novel ||= clue&.novel }

  validates :role, presence: true
  validates :age_at_event, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validate :participant_entity

  private

  def participant_entity
    if character.present? == novel_element.present?
      errors.add(:base, "select exactly one character or novel element")
    end
    if age_at_event.present? && character.blank?
      errors.add(:age_at_event, "can only be set for a character")
    end
  end
end
