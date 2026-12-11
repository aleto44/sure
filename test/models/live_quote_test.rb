require "test_helper"

class LiveQuoteTest < ActiveSupport::TestCase
  setup do
    @security = securities(:aapl)
    @tuesday = Date.new(2026, 6, 2)
    @holding = Holding.new(security: @security, currency: "USD", date: @tuesday, account_provider_id: SecureRandom.uuid,
                           updated_at: Time.zone.parse("2026-06-02 09:00 America/New_York"))
  end

  test "applies when quoted on the holding's day after the provider last wrote it" do
    assert quote_at("2026-06-02 10:15").applies_to?(@holding)
  end

  test "the provider wins when it wrote the holding after the quote" do
    @holding.updated_at = Time.zone.parse("2026-06-02 10:40 America/New_York")

    assert_not quote_at("2026-06-02 10:15").applies_to?(@holding)
  end

  test "an older day's quote never replaces a newer provider price" do
    @holding.date = @tuesday + 1

    assert_not quote_at("2026-06-02 15:59").applies_to?(@holding)
  end

  test "only provider holdings in the quote's currency" do
    assert_not quote_at("2026-06-02 10:15").applies_to?(Holding.new(@holding.attributes.merge("account_provider_id" => nil)))
    assert_not quote_at("2026-06-02 10:15", currency: "CAD").applies_to?(@holding)
  end

  test "trading date is New York's, so an evening quote stays on its day" do
    assert_equal @tuesday, quote_at("2026-06-02 19:30").trading_date
  end

  test "record! keeps one quote per security" do
    LiveQuote.record!(security: @security, price: 100, currency: "USD", quoted_at: 1.hour.ago)
    LiveQuote.record!(security: @security, price: 101, previous_close: 99, currency: "USD", quoted_at: 5.minutes.ago)

    quote = LiveQuote.find_by!(security: @security)
    assert_equal 101, quote.price
    assert_equal 99, quote.previous_close
    assert_equal 1, LiveQuote.where(security: @security).count
  end

  private
    def quote_at(time, currency: "USD")
      LiveQuote.new(security: @security, price: 100, currency: currency, quoted_at: Time.zone.parse("#{time} America/New_York"))
    end
end
