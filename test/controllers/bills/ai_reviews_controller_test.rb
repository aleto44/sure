require "test_helper"

class Bills::AiReviewsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @user.update!(preferences: (@user.preferences || {}).merge("preview_features_enabled" => true))
  end

  test "forbidden when AI is disabled" do
    stub_provider
    @user.update!(ai_enabled: false)

    post ai_review_bills_url

    assert_response :forbidden
  end

  test "forbidden without an LLM provider" do
    Provider::Registry.stubs(:preferred_llm_provider).returns(nil)

    post ai_review_bills_url

    assert_response :forbidden
  end

  test "redirects when the family has recurring transactions off" do
    stub_provider
    @user.family.update!(recurring_transactions_disabled: true)

    post ai_review_bills_url

    assert_redirected_to root_path
  end

  test "refuses GET" do
    route = Rails.application.routes.recognize_path("/bills/ai_review", method: :get)
    assert_equal "show", route[:action], "GET must never reach the review action"
  end

  private

    def stub_provider
      Provider::Registry.stubs(:preferred_llm_provider).returns(Object.new)
    end
end
