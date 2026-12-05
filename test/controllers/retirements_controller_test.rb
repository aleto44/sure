require "test_helper"

class RetirementsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @family = @user.family
  end

  test "the page renders with the family's balances and saved settings" do
    @family.update!(retirement_plan: { "retire_age" => 50 })

    get retirement_path

    assert_response :success
    assert_select "[data-controller='retirement']" do |element|
      plan = JSON.parse(element.first["data-retirement-plan-value"])
      baseline = JSON.parse(element.first["data-retirement-baseline-value"])
      assert_equal 50, plan["retire_age"]
      assert baseline.key?("brokerage")
    end
    assert_select "[data-retirement-target='field'][data-key='take_home']"
    assert_select "[data-retirement-target='spending']"
    assert_select "[data-retirement-target='group'][data-group='house'] [data-key='house_rate']"
    assert_select "[data-retirement-target='group'][data-group='spouse'] [data-key='spouse_income']"
  end

  test "saves the settings it knows and drops the rest" do
    patch retirement_path, params: { plan: { retire_age: 47, kids: [ 2028, 2030 ], ladder: false, secret: "x",
                                            spending_now: { "Home" => 30000 }, spending_retire: { "Travel" => 150 },
                                            house: true, house_term: 15, spouse: true, marriage_year: 2029 } }, as: :json

    assert_response :no_content
    plan = @family.reload.retirement_plan
    assert_equal 47, plan["retire_age"]
    assert_equal({ "Home" => 30000.0 }, plan["spending_now"])
    assert_equal({ "Travel" => 150.0 }, plan["spending_retire"])
    assert_equal [ 2028, 2030 ], plan["kids"]
    assert_equal false, plan["ladder"]
    assert_equal [ true, 15, true, 2029 ], plan.values_at("house", "house_term", "spouse", "marriage_year")
    assert_not plan.key?("secret")
  end

  test "the nav links to Retire and the account menu to Reports" do
    get root_path

    assert_select "a[href='#{retirement_path}']"
    assert_select "a[href='#{reports_path}']"
  end
end
