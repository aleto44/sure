class DeferredComp::Vesting < ApplicationRecord
  belongs_to :grant, class_name: "DeferredComp::Grant", inverse_of: :vestings

  validates :vests_on, presence: true
  validates :quantity, presence: true, numericality: { greater_than: 0 }

  def vested?(on = Date.current)
    vests_on <= on
  end
end
