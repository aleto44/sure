# A stock or ETF's latest intraday price from the live-quote service (Tiingo),
# kept only to fill in holding values between provider (Plaid) updates. The
# provider stays the source of truth: a quote is shown only while it is newer
# than what the provider last wrote, and it is never written into holdings,
# balances or price history.
class LiveQuote < ApplicationRecord
  MARKET_TIME_ZONE = "America/New_York"

  belongs_to :security

  validates :price, :currency, :quoted_at, presence: true

  def self.record!(security:, price:, currency:, quoted_at:, previous_close: nil)
    upsert(
      { security_id: security.id, price: price, previous_close: previous_close, currency: currency, quoted_at: quoted_at },
      unique_by: :security_id
    )
  end

  def trading_date
    quoted_at.in_time_zone(MARKET_TIME_ZONE).to_date
  end

  # Newer than the provider's data for this holding: priced on the holding's day
  # or later, and taken after the provider last wrote the holding. A provider
  # update that lands after the quote wins until the next quote.
  def applies_to?(holding)
    holding.account_provider_id.present? &&
      holding.security_id == security_id &&
      holding.currency == currency &&
      trading_date >= holding.date &&
      quoted_at > holding.updated_at
  end
end
