# == Schema Information
#
# Table name: novels
#
#  id                   :bigint           not null, primary key
#  cover                :string
#  publication_status   :string           default("draft"), not null
#  serialization_status :string           default("ongoing"), not null
#  synopsis             :text
#  title                :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  author_id            :bigint           not null
#
# Indexes
#
#  index_novels_on_author_id  (author_id)
#  index_novels_on_title      (title) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (author_id => authors.id) ON DELETE => restrict
#
class Novel < ApplicationRecord
  belongs_to :author

  has_many :chapters
  has_many :novel_writing_tasks
  has_many :characters
  has_many :novel_elements
  has_many :clues

  enum :serialization_status, %w[ongoing completed hiatus discontinued].index_with(&:itself),
    prefix: true, validate: true
  enum :publication_status, %w[draft published archived].index_with(&:itself),
    prefix: true, validate: true

  validates :title, presence: true, uniqueness: true
end
