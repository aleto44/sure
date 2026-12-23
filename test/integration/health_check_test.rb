require "test_helper"

# A deploy waits for this page before it calls a new version live. If it ever needed a sign-in or
# stopped answering, no new version could go live.
class HealthCheckTest < ActionDispatch::IntegrationTest
  test "the health check answers without signing in" do
    get "/up"

    assert_response :success
  end
end
