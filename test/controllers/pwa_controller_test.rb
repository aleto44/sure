require "test_helper"

class PwaControllerTest < ActionDispatch::IntegrationTest
  test "manifest responds successfully for html accept headers" do
    get "/manifest", headers: { "Accept" => "text/html" }

    assert_response :success
    assert_equal "application/manifest+json", response.media_type
    assert_includes response.body, '"start_url": "/"'
    assert_includes response.body, '"display": "standalone"'
    refute_includes response.body, "display_override"
  end

  test "service worker responds successfully without origin or referer headers" do
    get "/service-worker", headers: {
      "Accept" => "*/*",
      "DNT" => "1",
      "Sec-GPC" => "1"
    }

    assert_response :success
    assert_equal "application/javascript", response.media_type
  end

  test "version reports the deployed commit uncached" do
    Sure.stubs(:commit_sha).returns("abc123")

    get "/version"

    assert_response :success
    assert_equal({ "commit" => "abc123" }, response.parsed_body)
    assert_equal "no-store", response.headers["Cache-Control"]
  end

  test "pages carry their commit for the update card" do
    Sure.stubs(:commit_sha).returns("abc123")
    sign_in users(:family_admin)

    get root_url

    assert_select "#app-update[hidden][data-controller='app-update'][data-app-update-current-value='abc123'][data-app-update-url-value='/version']"
  end
end
