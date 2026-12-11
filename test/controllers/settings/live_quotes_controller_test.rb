require "test_helper"

class Settings::LiveQuotesControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @family = @user.family
  end

  test "shows the sign-up steps when not connected" do
    get settings_live_quotes_url

    assert_response :success
    assert_select "a[href='https://www.tiingo.com/account/api/token']"
    assert_select "input[type=password][name='live_quotes[tiingo_key]']"
  end

  test "connects a key Tiingo accepts and starts a refresh" do
    Family.any_instance.expects(:connect_live_quotes!).with("abc123def456").returns(true)

    assert_enqueued_with(job: RefreshLiveQuotesJob, args: [ @family.id ]) do
      patch settings_live_quotes_url, params: { live_quotes: { tiingo_key: " abc123def456\n" } }
    end

    assert_redirected_to settings_live_quotes_url
    assert_equal I18n.t("settings.live_quotes.update.connected"), flash[:notice]
  end

  test "a rejected key is not saved" do
    Family.any_instance.expects(:connect_live_quotes!).returns(false)

    assert_no_enqueued_jobs only: RefreshLiveQuotesJob do
      patch settings_live_quotes_url, params: { live_quotes: { tiingo_key: "nope" } }
    end

    assert_equal I18n.t("settings.live_quotes.update.rejected"), flash[:alert]
  end

  test "shows the connection and disconnects" do
    @family.update!(live_quotes_tiingo_key: "abc123", live_quotes_error: "Tiingo hourly request limit reached")

    get settings_live_quotes_url
    assert_response :success
    assert_select "input[type=password]", count: 0
    assert_match "Tiingo hourly request limit reached", response.body

    delete settings_live_quotes_url
    assert_redirected_to settings_live_quotes_url
    assert_not @family.reload.live_quotes_enabled?
  end

  test "update now queues a refresh" do
    @family.update!(live_quotes_tiingo_key: "abc123")

    assert_enqueued_with(job: RefreshLiveQuotesJob, args: [ @family.id ]) do
      post refresh_settings_live_quotes_url
    end
  end

  test "members can't see or change it" do
    sign_in users(:family_member)

    get settings_live_quotes_url
    assert_redirected_to root_url

    patch settings_live_quotes_url, params: { live_quotes: { tiingo_key: "abc123" } }
    assert_redirected_to root_url
    assert_not @family.reload.live_quotes_enabled?
  end
end
