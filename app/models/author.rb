# == Schema Information
#
# Table name: authors
#
#  id         :bigint           not null, primary key
#  avatar     :string
#  bio        :text
#  name       :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
class Author < ApplicationRecord
  has_many :novels

  validates :name, presence: true
end
