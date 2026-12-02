require "test_helper"

class DeferredComp::GrantsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @family = @user.family
  end

  test "the page and the form render" do
    get deferred_comp_path
    assert_response :success

    get new_deferred_comp_grant_path
    assert_response :success
    assert_select "template[data-deferred-comp-grant-target='template']"
  end

  test "creates a grant with its vesting dates" do
    assert_difference -> { @family.deferred_comp_grants.count } => 1, -> { DeferredComp::Vesting.count } => 2 do
      post deferred_comp_grants_path, params: { deferred_comp_grant: {
        kind: "cash", name: "2026 bonus", granted_on: "2026-03-13",
        vestings_attributes: { "0" => { vests_on: "2027-03-15", quantity: "5000" }, "1" => { vests_on: "2028-03-15", quantity: "5000" } }
      } }
    end
    assert_redirected_to deferred_comp_path
    assert_equal 10_000, @family.deferred_comp_grants.last.total
  end

  test "a grant without vesting dates comes back with the error" do
    assert_no_difference -> { @family.deferred_comp_grants.count } do
      post deferred_comp_grants_path, params: { deferred_comp_grant: { kind: "units", granted_on: "2026-03-13" } }
    end
    assert_response :unprocessable_entity
  end

  test "editing replaces removed vesting dates, and deleting removes the grant" do
    grant = @family.deferred_comp_grants.create!(kind: "units", granted_on: Date.new(2024, 3, 1),
                                                 vestings_attributes: [ { vests_on: "2026-04-01", quantity: 1 }, { vests_on: "2027-04-01", quantity: 1 } ])
    first, second = grant.vestings.to_a

    patch deferred_comp_grant_path(grant), params: { deferred_comp_grant: { vestings_attributes: {
      "0" => { id: first.id, vests_on: "2026-04-01", quantity: "1.5" }, "1" => { id: second.id, _destroy: "1" }
    } } }
    assert_redirected_to deferred_comp_path
    assert_equal [ 1.5 ], grant.reload.vestings.map(&:quantity)

    delete deferred_comp_grant_path(grant)
    assert_not DeferredComp::Grant.exists?(grant.id)
  end

  test "another family's grant can't be edited" do
    other = families(:empty).deferred_comp_grants.create!(kind: "cash", granted_on: Date.current,
                                                          vestings_attributes: [ { vests_on: Date.current, quantity: 1 } ])
    patch deferred_comp_grant_path(other), params: { deferred_comp_grant: { name: "x" } }
    assert_response :not_found
  end

  test "unit prices are added and shown on the dashboard widget" do
    post deferred_comp_prices_path, params: { deferred_comp_price: { effective_on: "2026-03-01", price: "100" } }
    assert_redirected_to deferred_comp_path
    assert_equal 100, @family.deferred_comp_prices.sole.price

    get root_path
    assert_response :success
    assert_select "[data-section-key='deferred_comp']"
  end
end
