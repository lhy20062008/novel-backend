# == Schema Information
#
# Table name: clue_sources
#
#  id         :bigint           not null, primary key
#  excerpt    :text
#  kind       :string           not null
#  locator    :string
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  chapter_id :bigint           not null
#  clue_id    :bigint           not null
#  novel_id   :bigint           not null
#
# Indexes
#
#  index_clue_sources_on_chapter_id  (chapter_id)
#  index_clue_sources_on_clue_id     (clue_id)
#
# Foreign Keys
#
#  fk_rails_...  ([novel_id, chapter_id] => chapters[novel_id, id]) ON DELETE => restrict
#  fk_rails_...  ([novel_id, clue_id] => clues[novel_id, id]) ON DELETE => cascade
#
class ClueSource < ApplicationRecord
  belongs_to :novel
  belongs_to :clue
  belongs_to :chapter

  before_validation { self.novel ||= clue&.novel }

  enum :kind, %w[mention confirmation refutation].index_with(&:itself), validate: true
end
