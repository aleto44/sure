class DeferredComp::Price < ApplicationRecord
  belongs_to :family

  validates :effective_on, presence: true, uniqueness: { scope: :family_id }
  validates :price, presence: true, numericality: { greater_than_or_equal_to: 0 }

  after_commit -> { DeferredComp::NetWorth.new(family).sync }
end
