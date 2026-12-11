require "test_helper"

class Family::LiveQuotableTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
    @account = @family.accounts.create!(name: "Brokerage", balance: 1000, currency: "USD", accountable: Investment.new)
    item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    provider = AccountProvider.create!(account: @account, provider: item.coinstats_accounts.create!(name: "Brokerage", currency: "USD"))
    @stock = Security.create!(ticker: "BRK.B", name: "Berkshire Hathaway B")
    @fund = Security.create!(ticker: "VFIAX", name: "Vanguard 500 Index Admiral")
    MarketClose.create!(security: @stock, date: Date.current - 1, price: 400, currency: "USD")
    [ @stock, @fund ].each do |security|
      @account.holdings.create!(security: security, date: Date.current, qty: 1, price: 400, amount: 400, currency: "USD", account_provider: provider)
    end
  end

  test "only exchange-traded securities in provider accounts get quotes" do
    assert_equal [ @stock ], @family.live_quotable_securities.to_a
  end

  test "refresh records a quote for each security Tiingo returns" do
    @family.update!(live_quotes_tiingo_key: "test-key")
    quoted_at = Time.zone.parse("2026-06-02 10:15 America/New_York")
    Provider::Tiingo.any_instance.expects(:fetch_live_quotes).with([ "BRK.B" ]).returns(
      Provider::Response.new(success?: true, data: [ Provider::Tiingo::LiveQuoteData.new(ticker: "brk-b", price: 410.5.to_d, previous_close: 400.to_d, quoted_at: quoted_at) ], error: nil)
    )

    @family.refresh_live_quotes!

    quote = LiveQuote.find_by!(security: @stock)
    assert_equal 410.5, quote.price
    assert_equal quoted_at, quote.quoted_at
    assert_not_nil @family.reload.live_quotes_refreshed_at
    assert_nil @family.live_quotes_error
  end

  test "a failed refresh keeps the error for the settings page and logs it" do
    @family.update!(live_quotes_tiingo_key: "test-key")
    Provider::Tiingo.any_instance.expects(:fetch_live_quotes).returns(
      Provider::Response.new(success?: false, data: nil, error: Provider::Tiingo::Error.new("Tiingo hourly request limit reached"))
    )

    assert_difference -> { DebugLogEntry.count } do
      @family.refresh_live_quotes!
    end

    assert_equal "Tiingo hourly request limit reached", @family.reload.live_quotes_error
    assert_equal 0, LiveQuote.count
  end

  test "refresh does nothing without a key" do
    Provider::Tiingo.any_instance.expects(:fetch_live_quotes).never

    @family.refresh_live_quotes!
  end

  test "connect saves the key only when Tiingo accepts it" do
    Provider::Tiingo.any_instance.stubs(:valid_key?).returns(Provider::Response.new(success?: false, data: nil, error: Provider::Tiingo::Error.new("401")))
    assert_not @family.connect_live_quotes!("badkey")
    assert_not @family.reload.live_quotes_enabled?

    Provider::Tiingo.any_instance.stubs(:valid_key?).returns(Provider::Response.new(success?: true, data: true, error: nil))
    assert @family.connect_live_quotes!("goodkey")
    assert_equal "goodkey", @family.reload.live_quotes_tiingo_key
  end
end
