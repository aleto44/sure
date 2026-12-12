# Live stock quotes (Tiingo) that fill in holding values between provider
# updates. The family's Tiingo key is kept encrypted and used for nothing else:
# upstream's price-history providers never see it, so provider data stays the
# source of truth. Only ticker symbols are sent.
module Family::LiveQuotable
  extend ActiveSupport::Concern

  # The key is encrypted by Family itself (`encrypts` there, where the encryption backfill's checks look).

  def live_quotes_enabled?
    live_quotes_tiingo_key.present?
  end

  # Saves the key once Tiingo accepts it. Returns whether it did.
  def connect_live_quotes!(key)
    response = Provider::Tiingo.new(key).valid_key?
    return false unless response.success? && response.data

    update!(live_quotes_tiingo_key: key, live_quotes_refreshed_at: nil, live_quotes_error: nil)
    true
  end

  def disconnect_live_quotes!
    update!(live_quotes_tiingo_key: nil, live_quotes_refreshed_at: nil, live_quotes_error: nil)
  end

  # Exchange-traded securities (those with recorded closes) held in provider
  # accounts, in US dollars: what the live-quote service covers.
  def live_quotable_securities
    account_ids = accounts.where(accountable_type: %w[Investment Crypto]).pluck(:id)
    holdings = Holding::CurrentForInvestmentAccounts.new(account_ids).relation
      .where.not(account_provider_id: nil).where.not(qty: 0).where(currency: "USD")

    Security.where(id: holdings.select(:security_id))
            .where(id: MarketClose.select(:security_id))
            .where.not(ticker: [ nil, "" ])
  end

  def refresh_live_quotes!
    return unless live_quotes_enabled?

    securities = live_quotable_securities.to_a
    if securities.any?
      response = Provider::Tiingo.new(live_quotes_tiingo_key).fetch_live_quotes(securities.map(&:ticker))
      return record_live_quotes_failure(response.error, securities.size) unless response.success?

      quotes = response.data.index_by(&:ticker)
      securities.each do |security|
        quote = quotes[Provider::Tiingo.live_ticker(security.ticker)]
        next unless quote

        LiveQuote.record!(security: security, price: quote.price, previous_close: quote.previous_close,
                          currency: "USD", quoted_at: quote.quoted_at)
      end
    end

    update_columns(live_quotes_refreshed_at: Time.current, live_quotes_error: nil)
  end

  private
    def record_live_quotes_failure(error, securities_count)
      message = error&.message.to_s.truncate(250)
      update_columns(live_quotes_error: message.presence || "Unknown error")
      DebugLogEntry.capture(
        category: "provider_sync",
        level: "warn",
        message: "Live quotes refresh failed",
        source: self.class.name,
        provider_key: "tiingo",
        family: self,
        metadata: { error_class: error&.class&.name, error: message, securities: securities_count }
      )
      nil
    end
end
