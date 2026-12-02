require "test_helper"

class InvestmentStatement::DayChangeTest < ActiveSupport::TestCase
  setup do
    @security = securities(:aapl)
    @tuesday = Date.new(2026, 6, 2)
  end

  test "compares today's value with the same shares at the previous close" do
    close(@tuesday - 1, 100)

    change = day_change_for(holding(on: @tuesday, qty: 10, price: 110))

    assert_equal 100, change.amount
    assert_equal 1000, change.previous
  end

  test "a price dated on a weekend shows Friday's move" do
    friday = Date.new(2026, 6, 5)
    close(friday - 1, 100)
    close(friday, 90)

    change = day_change_for(holding(on: friday + 1, qty: 10, price: 90))

    assert_equal(-100, change.amount)
  end

  test "no change when the price is older than the last close, there's no close, or the last one is too old" do
    close(@tuesday, 100)
    assert_nil day_change_for(holding(on: @tuesday - 1, qty: 10, price: 100)) # an account reporting a day late

    assert_nil day_change_for(holding(on: @tuesday, qty: 10, price: 100, security: securities(:msft)))

    MarketClose.delete_all
    close(@tuesday - 10, 100)
    assert_nil day_change_for(holding(on: @tuesday, qty: 10, price: 100))
  end

  private
    def close(date, price)
      MarketClose.create!(security: @security, date: date, price: price, currency: "USD")
    end

    def holding(on:, qty:, price:, security: @security)
      Holding.new(security: security, date: on, qty: qty, price: price, amount: qty * price, currency: "USD")
    end

    def day_change_for(h)
      InvestmentStatement::DayChange.new([ h ]).for(h)
    end
end
