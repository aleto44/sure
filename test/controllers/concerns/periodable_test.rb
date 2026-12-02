require "test_helper"

class PeriodableTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)

    @start_date = 15.days.ago.to_date
    @end_date = 5.days.ago.to_date
  end

  test "start_date and end_date params build a custom period" do
    get root_path, params: { start_date: @start_date.to_s, end_date: @end_date.to_s }

    assert_response :success
    assert_custom_range @start_date, @end_date
  end

  test "invalid start_date or end_date falls back to last 30 days" do
    get root_path, params: { start_date: "not-a-date", end_date: @end_date.to_s }

    assert_response :success
    assert_active_preset "last_30_days"
  end

  test "start_date and end_date range where start is after end falls back to last 30 days" do
    get root_path, params: { start_date: @end_date.to_s, end_date: @start_date.to_s }

    assert_response :success
    assert_active_preset "last_30_days"
  end

  test "start_date without end_date is ignored and the user's default period wins" do
    @user.update!(default_period: "last_7_days")

    get root_path, params: { start_date: @start_date.to_s }

    assert_response :success
    # 7D has no segment of its own in the range bar: it shows as a custom range.
    assert_custom_range Period.last_7_days.start_date, Period.last_7_days.end_date
  end

  test "start_date and end_date do not persist as the user's default period" do
    @user.update!(default_period: "last_7_days")

    get root_path, params: { start_date: @start_date.to_s, end_date: @end_date.to_s }

    assert_equal "last_7_days", @user.reload.default_period
  end

  test "start_date and end_date take precedence over a period param" do
    get root_path, params: { period: "last_7_days", start_date: @start_date.to_s, end_date: @end_date.to_s }

    assert_response :success
    assert_custom_range @start_date, @end_date
  end

  private
    def assert_active_preset(key)
      assert_select "a.segmented-control__segment--active[aria-current='true']", text: I18n.t("UI.range_bar.presets.#{key}")
    end

    def assert_custom_range(start_date, end_date)
      assert_select "button.segmented-control__segment--active[aria-pressed='true']", text: I18n.t("UI.range_bar.custom")
      assert_select "form#range-bar-custom input[name='start_date'][value='#{start_date.iso8601}']"
      assert_select "form#range-bar-custom input[name='end_date'][value='#{end_date.iso8601}']"
    end
end
