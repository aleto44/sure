require "test_helper"

class LiveQuote::OverlayTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
    @family.update!(live_quotes_tiingo_key: "test-key")
    @account = @family.accounts.create!(name: "Brokerage", balance: 1500, cash_balance: 500, currency: "USD", accountable: Investment.new)
    item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    @provider = AccountProvider.create!(account: @account, provider: item.coinstats_accounts.create!(name: "Brokerage", currency: "USD"))
    @security = Security.create!(ticker: "KO", name: "Coca-Cola")
    # Dated like a quote: New York's trading day (Date.current is UTC here, a day ahead after 7 pm New York).
    @holding = @account.holdings.create!(security: @security, date: Time.current.in_time_zone("America/New_York").to_date, qty: 10, price: 100, amount: 1000,
                                         currency: "USD", account_provider: @provider)
    @holding.update_columns(updated_at: 1.hour.ago)
  end

  test "a newer quote changes the holding in memory only and locks it" do
    LiveQuote.record!(security: @security, price: 105, currency: "USD", quoted_at: 1.minute.ago)

    holding = overlay.apply(Holding.where(id: @holding.id)).first

    assert_equal 105, holding.price
    assert_equal 1050, holding.amount
    assert_equal 50, holding.live_quote_adjustment
    assert holding.readonly?
    assert_raises(ActiveRecord::ReadOnlyRecord) { holding.save! }
    assert_equal 100, @holding.reload.price
  end

  test "balances, net worth and portfolio value include the quote; the stored balance doesn't change" do
    LiveQuote.record!(security: @security, price: 105, currency: "USD", quoted_at: 1.minute.ago)

    assert_equal 50, overlay.balance_adjustment(@account)
    assert_equal Money.new(1550, "USD"), @account.live_balance_money
    assert_equal 1550, InvestmentStatement.new(@family, user: users(:empty)).portfolio_value
    assert_equal 1550, BalanceSheet.new(@family, user: users(:empty)).net_worth
    assert_equal 1500, @account.reload.balance
  end

  test "as_of is the newest applied quote's time" do
    quoted_at = 2.minutes.ago.change(usec: 0)
    LiveQuote.record!(security: @security, price: 105, currency: "USD", quoted_at: quoted_at)

    assert_equal quoted_at, overlay.as_of
  end

  test "the provider's newer update wins" do
    LiveQuote.record!(security: @security, price: 105, currency: "USD", quoted_at: 2.hours.ago)

    assert_nil overlay.apply(Holding.where(id: @holding.id)).first.live_quote
    assert_equal 0, overlay.balance_adjustment(@account)
    assert_nil overlay.as_of
  end

  test "nothing changes without a key" do
    LiveQuote.record!(security: @security, price: 105, currency: "USD", quoted_at: 1.minute.ago)
    @family.update!(live_quotes_tiingo_key: nil)

    assert_equal 100, overlay.apply(Holding.where(id: @holding.id)).first.price
    assert_equal 0, overlay.balance_adjustment(@account)
  end

  private
    def overlay
      LiveQuote::Overlay.new(@family)
    end
end
