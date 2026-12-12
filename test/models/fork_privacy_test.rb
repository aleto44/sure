require "test_helper"

# The fork sends nothing but bank data to Plaid. These pin the upstream fallbacks it turns off, so an upstream
# merge that brings them back fails here.
class ForkPrivacyTest < ActiveSupport::TestCase
  test "no keyless Yahoo Finance stands in for a securities provider without a key" do
    Setting.stubs(:enabled_securities_providers).returns([ "twelve_data" ])
    Provider::Registry.any_instance.stubs(:get_provider).returns(nil)
    Provider::YahooFinance.expects(:new).never

    assert_empty Security.providers
  end

  test "no keyless Frankfurter stands in for an exchange-rate provider without a key" do
    ClimateControl.modify("EXCHANGE_RATE_PROVIDER" => "twelve_data", "TWELVE_DATA_API_KEY" => nil) do
      Setting.stubs(:twelve_data_api_key).returns(nil)

      assert_equal "twelve_data", ExchangeRate.provider_name
      assert_nil ExchangeRate.provider
    end
  end

  test "account logos are never looked up" do
    account = accounts(:depository)
    account.stubs(:institution_domain).returns("example.com")

    assert_equal [], Account::LogoFetcher.new(account).candidates
    assert_not Account::LogoFetcher.new(account).fetch(auto: true)
  end

  test "no weekly cleanup chat or logo backfill is scheduled" do
    schedule = YAML.load_file(Rails.root.join("config/schedule.yml"))

    assert_not schedule.key?("weekly_cleanup")
    assert_not schedule.key?("backfill_account_logos")
  end
end
