require "test_helper"

class DeferredComp::SummaryTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
    @family.deferred_comp_prices.create!(effective_on: Date.new(2025, 3, 1), price: 80)
    @family.deferred_comp_prices.create!(effective_on: Date.new(2026, 3, 1), price: 100)
    @family.deferred_comp_grants.create!(kind: "cash", granted_on: Date.new(2026, 3, 13),
                                         vestings_attributes: [ { vests_on: "2027-03-15", quantity: 5_000 }, { vests_on: "2028-03-15", quantity: 5_000 } ])
    @family.deferred_comp_grants.create!(kind: "units", granted_on: Date.new(2024, 3, 1),
                                         vestings_attributes: [ { vests_on: "2026-04-01", quantity: 0.5 }, { vests_on: "2027-04-01", quantity: 0.5 } ])
    @summary = DeferredComp::Summary.new(@family, on: Date.new(2026, 12, 2))
  end

  test "values what's still vesting at today's unit price" do
    assert_equal 100, @summary.price
    assert_equal 25.0, @summary.price_change_percent
    assert_equal 10_000 + 0.5 * 100, @summary.unvested_value
  end

  test "groups future vestings by year" do
    years = @summary.years

    assert_equal [ 2027, 2028 ], years.map(&:year)
    assert_equal [ [ Date.new(2027, 3, 15), "cash", 5_000 ], [ Date.new(2027, 4, 1), "units", 50 ] ],
                 years.first.items.map { |i| [ i.date, i.grant.kind, i.value ] }
    assert_equal 5_050, years.first.total
    assert_equal 5_000, years.last.total
  end

  test "each unit price comes with its change from the year before" do
    points = @summary.price_points

    assert_equal [ nil, 25.0 ], points.map(&:change_percent)
    assert_equal [ 80, 100 ], points.map(&:price)
  end

  test "the next vesting is the earliest date still ahead, with everything vesting that day" do
    assert_equal Date.new(2027, 3, 15), @summary.next_vesting.vests_on
    assert_equal 5_000, @summary.next_vesting_value
  end

  test "grant cards: what's paid out at each year's price, what's next, and still-vesting grants first" do
    @family.deferred_comp_grants.create!(kind: "units", granted_on: Date.new(2021, 3, 1),
                                         vestings_attributes: [ { vests_on: "2025-04-01", quantity: 1 } ])
    summary = DeferredComp::Summary.new(@family, on: Date.new(2026, 12, 2))

    units_2024 = summary.rows.find { |r| r.grant.granted_on == Date.new(2024, 3, 1) }
    assert_equal 50, units_2024.paid_value # 0.5 vested on 4/1/2026, at the 2026 price
    assert_equal Date.new(2027, 4, 1), units_2024.next_vesting.vests_on
    assert_equal 50, units_2024.percent_vested

    groups = summary.rows_by_status
    assert_equal %w[cash units], groups[:vesting].map { |r| r.grant.kind }
    assert_equal [ 80 ], groups[:done].map(&:paid_value) # paid on 4/1/2025 at the 2025 price
  end
end
