require "test_helper"

class Provider::TiingoLiveQuotesTest < ActiveSupport::TestCase
  setup do
    @provider = Provider::Tiingo.new("test-token")
    @provider.stubs(:throttle_request)
  end

  test "fetches every ticker in one IEX request, with the token in a header" do
    stub = stub_request(:get, "https://api.tiingo.com/iex/")
      .with(query: { "tickers" => "ko,brk-b" }, headers: { "Authorization" => "Token test-token" })
      .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: [
        { ticker: "KO", tngoLast: 96.94, last: 96.93, prevClose: 95.18, timestamp: "2026-12-11T16:45:02.123+00:00" },
        { ticker: "BRK-B", tngoLast: nil, last: 410.5, prevClose: 400, timestamp: "2026-12-11T16:44:00+00:00" },
        { ticker: "NOPE", tngoLast: nil, last: nil, timestamp: nil }
      ].to_json)

    response = @provider.fetch_live_quotes([ "KO", "BRK.B" ])

    assert_requested stub
    assert response.success?
    ko, brk = response.data
    assert_equal [ "ko", "brk-b" ], response.data.map(&:ticker)
    assert_equal 96.94.to_d, ko.price
    assert_equal 95.18.to_d, ko.previous_close
    assert_equal Time.utc(2026, 12, 11, 16, 45, 2.123r), ko.quoted_at
    assert_equal 410.5.to_d, brk.price
  end

  test "a rejected token is a failed response" do
    stub_request(:get, "https://api.tiingo.com/iex/").with(query: hash_including({})).to_return(status: 401, body: { detail: "Invalid token." }.to_json)

    assert_not @provider.fetch_live_quotes([ "KO" ]).success?
  end

  test "valid_key? asks Tiingo's test endpoint" do
    stub_request(:get, "https://api.tiingo.com/api/test").with(headers: { "Authorization" => "Token test-token" })
      .to_return(status: 200, body: { message: "You successfully sent a request" }.to_json)

    response = @provider.valid_key?

    assert response.success?
    assert response.data
  end
end
