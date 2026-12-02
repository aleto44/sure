require "test_helper"

class DeferredComp::NetWorthTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
  end

  test "vested options above their strike go into one asset account, kept at that value" do
    travel_to Date.new(2026, 12, 2) do
      @family.deferred_comp_prices.create!(effective_on: Date.new(2026, 3, 1), price: 100)
      grant = @family.deferred_comp_grants.create!(
        kind: "options", granted_on: Date.new(2022, 3, 1), strike_price: 60,
        vestings_attributes: [ { vests_on: "2025-04-01", quantity: 9 }, { vests_on: "2027-04-01", quantity: 3 } ]
      )

      account = @family.reload.deferred_comp_account
      assert account.present?
      assert_equal "OtherAsset", account.accountable_type
      assert_equal 360, account.balance # 9 vested x (100 - 60); the unvested 3 stay out

      grant.update!(exercised_quantity: 4)
      assert_equal 200, DeferredComp::NetWorth.new(@family).value
    end
  end

  test "units, deferred cash and underwater options add nothing to net worth" do
    @family.deferred_comp_prices.create!(effective_on: 1.year.ago.to_date, price: 80)
    @family.deferred_comp_grants.create!(kind: "units", granted_on: 2.years.ago.to_date,
                                         vestings_attributes: [ { vests_on: 1.year.ago.to_date, quantity: 1 } ])
    @family.deferred_comp_grants.create!(kind: "cash", granted_on: 1.year.ago.to_date,
                                         vestings_attributes: [ { vests_on: 1.year.from_now.to_date, quantity: 5_000 } ])
    @family.deferred_comp_grants.create!(kind: "options", granted_on: 2.years.ago.to_date, strike_price: 150,
                                         vestings_attributes: [ { vests_on: 1.year.ago.to_date, quantity: 6 } ])

    assert_equal 0, DeferredComp::NetWorth.new(@family).value
    assert_nil @family.reload.deferred_comp_account
  end
end
