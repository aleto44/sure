class DeferredComp::Grant < ApplicationRecord
  KINDS = %w[cash units options].freeze
  COLORS = { "cash" => "var(--color-green-500)", "units" => "var(--color-blue-500)", "options" => "var(--color-violet-500)" }.freeze

  belongs_to :family
  has_many :vestings, -> { order(:vests_on) }, class_name: "DeferredComp::Vesting", inverse_of: :grant, dependent: :destroy
  accepts_nested_attributes_for :vestings, allow_destroy: true, reject_if: ->(a) { a[:vests_on].blank? && a[:quantity].blank? }

  validates :kind, inclusion: { in: KINDS }
  validates :granted_on, :currency, presence: true
  validates :strike_price, presence: true, numericality: { greater_than_or_equal_to: 0 }, if: :options?
  validates :exercised_quantity, numericality: { greater_than_or_equal_to: 0 }
  validate :has_vestings
  validate :exercised_within_vested, if: :options?
  validate :expires_after_grant, if: :options?

  before_validation { self.currency ||= family&.currency }
  before_validation { self.strike_price = nil unless options? }
  before_validation { self.expires_on = nil unless options? }
  after_commit -> { DeferredComp::NetWorth.new(family).sync }

  scope :ordered, -> { order(granted_on: :desc, created_at: :desc) }

  KINDS.each { |k| define_method(:"#{k}?") { kind == k } }

  def display_name
    name.presence || I18n.t("deferred_comp.kinds.#{kind}") + " " + granted_on.year.to_s
  end

  def total
    live_vestings.sum(&:quantity)
  end

  def vested(on = Date.current)
    live_vestings.select { |v| v.vested?(on) }.sum(&:quantity)
  end

  def unvested(on = Date.current)
    total - vested(on)
  end

  # Options vested and not yet exercised or sold; none once they've expired.
  def outstanding(on = Date.current)
    return 0.to_d if expired?(on)
    [ vested(on) - exercised_quantity.to_d, 0 ].max
  end

  def expired?(on = Date.current)
    expires_on.present? && expires_on <= on
  end

  # Within a year of expiring, while there are still options to act on.
  def expiring_soon?(on = Date.current)
    expires_on.present? && !expired?(on) && expires_on <= on.next_year
  end

  # The term of the family's latest options grant, to suggest for the next one.
  def self.usual_option_term_years(family)
    last = family.deferred_comp_grants.where(kind: "options").where.not(expires_on: nil).order(granted_on: :desc).first
    last && ((last.expires_on - last.granted_on) / 365.25).round
  end

  # What one unit (or option) is worth at `price`; cash is its own amount.
  def value_per(price)
    case kind
    when "cash" then 1
    when "units" then price.to_d
    when "options" then [ price.to_d - strike_price.to_d, 0 ].max
    end
  end

  # Equal yearly installments: `count` of them, the first on `first_on`.
  def self.schedule(total:, count:, first_on:)
    count = count.to_i.clamp(1, 20)
    total = total.to_d
    each = (total / count).round(4)
    count.times.map do |i|
      qty = i == count - 1 ? total - each * (count - 1) : each
      { vests_on: first_on.to_date.next_year(i), quantity: qty }
    end
  end

  private
    def live_vestings
      vestings.reject(&:marked_for_destruction?)
    end

    def has_vestings
      errors.add(:base, I18n.t("deferred_comp.errors.no_vestings")) if live_vestings.empty?
    end

    def expires_after_grant
      errors.add(:expires_on, :greater_than, count: granted_on) if expires_on && granted_on && expires_on <= granted_on
    end

    def exercised_within_vested
      errors.add(:exercised_quantity, I18n.t("deferred_comp.errors.exercised_too_many")) if exercised_quantity.to_d > vested
    end
end
