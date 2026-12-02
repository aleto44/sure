require "test_helper"

class DeferredComp::GrantTest < ActiveSupport::TestCase
  setup do
    @family = families(:dylan_family)
  end

  test "schedule splits a total into equal yearly installments, the last taking the remainder" do
    rows = DeferredComp::Grant.schedule(total: 2, count: 3, first_on: Date.new(2026, 4, 1))

    assert_equal [ Date.new(2026, 4, 1), Date.new(2027, 4, 1), Date.new(2028, 4, 1) ], rows.map { |r| r[:vests_on] }
    assert_equal [ 0.6667, 0.6667, 0.6666 ].map(&:to_d), rows.map { |r| r[:quantity] }
    assert_equal 2, rows.sum { |r| r[:quantity] }
  end

  test "total, vested and unvested come from the vesting dates" do
    grant = build_grant(kind: "units", vestings: [ [ "2026-04-01", 0.5 ], [ "2027-04-01", 0.5 ], [ "2028-04-01", 0.5 ] ])

    assert_equal 1.5, grant.total
    assert_equal 0.5, grant.vested(Date.new(2026, 12, 1))
    assert_equal 1.0, grant.unvested(Date.new(2026, 12, 1))
  end

  test "options are worth the price above their strike, never less than nothing" do
    grant = build_grant(kind: "options", strike_price: 60, vestings: [ [ "2022-04-01", 9 ] ])

    assert_equal 40, grant.value_per(100)
    assert_equal 0, grant.value_per(50)
  end

  test "options need a strike, and can't have more exercised than vested" do
    grant = build_grant(kind: "options", vestings: [ [ "2022-04-01", 2 ], [ "2099-04-01", 2 ] ])
    assert_not grant.valid?
    assert grant.errors.of_kind?(:strike_price, :blank)

    grant.strike_price = 100
    grant.exercised_quantity = 3
    assert_not grant.valid?
    assert grant.errors.added?(:exercised_quantity, I18n.t("deferred_comp.errors.exercised_too_many"))
  end

  test "a grant needs at least one vesting date" do
    grant = @family.deferred_comp_grants.new(kind: "cash", granted_on: Date.current)

    assert_not grant.valid?
    assert_includes grant.errors[:base], I18n.t("deferred_comp.errors.no_vestings")
  end

  test "expired options are no longer held, and an expiry must come after the grant" do
    grant = build_grant(kind: "options", strike_price: 60, vestings: [ [ "2022-04-01", 4 ] ])
    grant.expires_on = Date.new(2032, 3, 1)

    assert_equal 4, grant.outstanding(Date.new(2031, 12, 1))
    assert grant.expiring_soon?(Date.new(2031, 12, 1))
    assert_equal 0, grant.outstanding(Date.new(2032, 3, 1))
    assert grant.expired?(Date.new(2032, 3, 1))

    grant.expires_on = Date.new(2021, 1, 1)
    assert_not grant.valid?
    assert grant.errors.of_kind?(:expires_on, :greater_than)
  end

  test "the next options grant is offered the term of the last one" do
    @family.deferred_comp_grants.create!(kind: "options", granted_on: Date.new(2020, 3, 1), strike_price: 10,
                                         expires_on: Date.new(2030, 3, 1), vestings_attributes: [ { vests_on: "2021-03-01", quantity: 1 } ])

    assert_equal 10, DeferredComp::Grant.usual_option_term_years(@family)
  end

  private
    def build_grant(kind:, vestings:, strike_price: nil)
      @family.deferred_comp_grants.new(
        kind: kind, granted_on: Date.new(2022, 3, 1), strike_price: strike_price,
        vestings_attributes: vestings.map { |d, q| { vests_on: d, quantity: q } }
      )
    end
end
