# A security's official close on one trading day, as a provider reported it.
class MarketClose < ApplicationRecord
  belongs_to :security

  # Plaid security types that trade through the day. Mutual funds price once,
  # after the close, and brokerages often report them a day late, so a change
  # "on the day" would be yesterday's move; they get no closes and so no day change.
  INTRADAY_PLAID_TYPES = %w[equity etf derivative cryptocurrency].freeze

  validates :date, :price, :currency, presence: true

  def self.record_from_plaid(security:, plaid_security:)
    return unless plaid_security && INTRADAY_PLAID_TYPES.include?(plaid_security["type"])

    price = plaid_security["close_price"]
    date = plaid_security["close_price_as_of"]
    return if price.blank? || date.blank?

    upsert(
      { security_id: security.id, date: Date.parse(date.to_s), price: BigDecimal(price.to_s),
        currency: plaid_security["iso_currency_code"].presence || "USD" },
      unique_by: %i[security_id date]
    )
  rescue ArgumentError, Date::Error => e
    Rails.logger.warn("Skipping Plaid close for #{security.ticker}: #{e.message}")
  end
end
