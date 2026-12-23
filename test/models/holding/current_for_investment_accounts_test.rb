require "test_helper"

class Holding::CurrentForInvestmentAccountsTest < ActiveSupport::TestCase
  setup do
    @family = families(:empty)
    @account = @family.accounts.create!(
      name: "Investment",
      balance: 2100,
      currency: "USD",
      accountable: Investment.new
    )
  end

  test "returns the latest provider import day while preserving per-security price dates" do
    coinstats_item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    coinstats_account = coinstats_item.coinstats_accounts.create!(name: "Brokerage", currency: "USD")
    account_provider = AccountProvider.create!(account: @account, provider: coinstats_account)

    current_holding = create_holding("AAPL", date: Date.current, account_provider: account_provider)
    stale_holding = create_holding("STALE", date: 1.day.ago.to_date, account_provider: account_provider)
    older_price_current_holding = create_holding("MSFT", date: 1.day.ago.to_date, account_provider: account_provider)
    stale_holding.update_columns(created_at: 2.days.ago, updated_at: 2.days.ago)

    assert_equal [ current_holding.id, older_price_current_holding.id ].sort,
                 described_query.pluck(:id).sort
  end

  test "returns the latest holding per security for a manual account" do
    security = Security.create!(ticker: "AAPL", name: "Apple")
    create_holding_for_security(security, date: 2.days.ago.to_date, qty: 1)
    latest = create_holding_for_security(security, date: Date.current, qty: 2)

    assert_equal [ latest.id ], described_query.pluck(:id)
  end

  test "resolves the latest provider import day per account" do
    other_account = @family.accounts.create!(
      name: "Second investment",
      balance: 100,
      currency: "USD",
      accountable: Investment.new
    )
    coinstats_item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    first_provider = AccountProvider.create!(
      account: @account,
      provider: coinstats_item.coinstats_accounts.create!(name: "First", currency: "USD")
    )
    second_provider = AccountProvider.create!(
      account: other_account,
      provider: coinstats_item.coinstats_accounts.create!(name: "Second", currency: "USD")
    )

    current_first = create_holding("AAPL", date: Date.current, account_provider: first_provider)
    # A position the provider stopped reporting (sold) is no longer rewritten.
    stale_first = create_holding("STALE", date: 3.days.ago.to_date, account_provider: first_provider)
    stale_first.update_columns(updated_at: 3.days.ago)

    # The second account last imported yesterday; that day is still its latest.
    current_second = other_account.holdings.create!(
      security: Security.create!(ticker: "MSFT", name: "MSFT"),
      date: 1.day.ago.to_date, qty: 1, price: 100, amount: 100, currency: "USD",
      account_provider: second_provider
    )
    current_second.update_columns(updated_at: 1.day.ago)

    relation = Holding::CurrentForInvestmentAccounts.new([ @account.id, other_account.id ]).relation

    assert_equal [ current_first.id, current_second.id ].sort, relation.pluck(:id).sort
  end

  test "takes each security's newest snapshot when one sync wrote two" do
    coinstats_item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    provider = AccountProvider.create!(account: @account, provider: coinstats_item.coinstats_accounts.create!(name: "First", currency: "USD"))
    security = Security.create!(ticker: "KO", name: "Coca-Cola")

    @account.holdings.create!(security: security, date: 1.day.ago.to_date, qty: 1, price: 100, amount: 100, currency: "USD", account_provider: provider)
    newest = @account.holdings.create!(security: security, date: Date.current, qty: 1, price: 101, amount: 101, currency: "USD", account_provider: provider)

    assert_equal [ newest.id ], Holding::CurrentForInvestmentAccounts.new([ @account.id ]).relation.pluck(:id)
  end

  test "keeps a provider holding a later sync left unchanged" do
    coinstats_item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    provider = AccountProvider.create!(account: @account, provider: coinstats_item.coinstats_accounts.create!(name: "First", currency: "USD"))

    rewritten = create_holding("AAPL", date: Date.current, account_provider: provider)
    unchanged = create_holding("VFIAX", date: 1.day.ago.to_date, account_provider: provider)
    unchanged.update_columns(updated_at: 20.hours.ago)

    assert_equal [ rewritten.id, unchanged.id ].sort, Holding::CurrentForInvestmentAccounts.new([ @account.id ]).relation.pluck(:id).sort
  end

  test "selects provider and manual holdings independently when queried together" do
    coinstats_item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    coinstats_account = coinstats_item.coinstats_accounts.create!(name: "Brokerage", currency: "USD")
    account_provider = AccountProvider.create!(account: @account, provider: coinstats_account)
    provider_holding = create_holding("AAPL", date: Date.current, account_provider: account_provider)

    manual_account = create_manual_account
    security = Security.create!(ticker: "MSFT", name: "MSFT")
    create_holding_for_security(security, date: 1.day.ago.to_date, account: manual_account)
    manual_latest = create_holding_for_security(security, date: Date.current, account: manual_account)

    assert_equal [ provider_holding.id, manual_latest.id ].sort,
                 described_query([ @account.id, manual_account.id ]).pluck(:id).sort
  end

  test "excludes foreign-currency holdings for a manual account" do
    security = Security.create!(ticker: "AAPL", name: "Apple")
    usd_holding = create_holding_for_security(security, date: 1.day.ago.to_date)
    create_holding_for_security(security, date: Date.current, currency: "EUR")

    assert_equal [ usd_holding.id ], described_query.pluck(:id)
  end

  test "omits a security whose latest holding has zero quantity" do
    security = Security.create!(ticker: "AAPL", name: "Apple")
    create_holding_for_security(security, date: 1.day.ago.to_date, qty: 5)
    create_holding_for_security(security, date: Date.current, qty: 0)

    assert_empty described_query.pluck(:id)
  end

  test "a linked account's calculated rows neither move nor join its latest provider day" do
    coinstats_item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
    account_provider = AccountProvider.create!(
      account: @account,
      provider: coinstats_item.coinstats_accounts.create!(name: "Brokerage", currency: "USD")
    )

    provider_holding = create_holding("AAPL", date: 1.day.ago.to_date, account_provider: account_provider)
    provider_holding.update_columns(updated_at: 1.day.ago)

    # Reverse-calculated history, rewritten today and on the import day respectively.
    create_holding("OLD1", date: 3.days.ago.to_date)
    create_holding("OLD2", date: 3.days.ago.to_date).update_columns(updated_at: 1.day.ago)

    assert_equal [ provider_holding.id ], described_query.pluck(:id)
  end

  test "a sold position drops out once it was last written over 36 hours before the latest sync" do
    provider = link_provider(@account)
    synced_at = Time.current.change(usec: 0)

    reported = create_holding("AAPL", date: Date.current, account_provider: provider)
    at_cutoff = create_holding("MSFT", date: 2.days.ago.to_date, account_provider: provider)
    past_cutoff = create_holding("SOLD", date: 2.days.ago.to_date, account_provider: provider)
    reported.update_columns(updated_at: synced_at)
    at_cutoff.update_columns(updated_at: synced_at - 36.hours)
    past_cutoff.update_columns(updated_at: synced_at - 36.hours - 1.second)

    assert_equal [ reported.id, at_cutoff.id ].sort, described_query.pluck(:id).sort
  end

  test "a provider security's newest snapshot goes by its date, not by when it was written" do
    provider = link_provider(@account)
    security = Security.create!(ticker: "KO", name: "Coca-Cola")
    older = create_holding_for_security(security, date: 1.day.ago.to_date, account_provider: provider)
    newest = create_holding_for_security(security, date: Date.current, account_provider: provider)
    newest.update_columns(updated_at: older.updated_at - 1.hour)

    assert_equal [ newest.id ], described_query.pluck(:id)
  end

  test "omits a provider security whose newest snapshot has zero quantity" do
    provider = link_provider(@account)
    security = Security.create!(ticker: "KO", name: "Coca-Cola")
    create_holding_for_security(security, date: 1.day.ago.to_date, qty: 5, account_provider: provider)
    create_holding_for_security(security, date: Date.current, qty: 0, account_provider: provider)

    assert_empty described_query.pluck(:id)
  end

  test "a provider security held in two currencies keeps the newest snapshot of each" do
    provider = link_provider(@account)
    security = Security.create!(ticker: "KO", name: "Coca-Cola")
    create_holding_for_security(security, date: 2.days.ago.to_date, currency: "USD", account_provider: provider)
    usd = create_holding_for_security(security, date: 1.day.ago.to_date, currency: "USD", account_provider: provider)
    create_holding_for_security(security, date: 1.day.ago.to_date, currency: "EUR", account_provider: provider)
    eur = create_holding_for_security(security, date: Date.current, currency: "EUR", account_provider: provider)

    assert_equal [ usd.id, eur.id ].sort, described_query.pluck(:id).sort
  end

  test "an account whose provider stopped syncing keeps its last import, not calculated rows" do
    provider = link_provider(@account)
    last_import = create_holding("AAPL", date: 30.days.ago.to_date, account_provider: provider)
    last_import.update_columns(updated_at: 30.days.ago)
    create_holding_for_security(last_import.security, date: Date.current)
    create_holding("MSFT", date: Date.current)

    assert_equal [ last_import.id ], described_query.pluck(:id)
  end

  test "manual accounts sharing a security each keep their own latest row in their own currency" do
    euro_account = create_manual_account(currency: "EUR")
    security = Security.create!(ticker: "AAPL", name: "Apple")

    # Both currencies on the same day: only the account's own counts.
    usd = create_holding_for_security(security, date: Date.current, currency: "USD")
    create_holding_for_security(security, date: Date.current, currency: "EUR")
    create_holding_for_security(security, date: 3.days.ago.to_date, currency: "EUR", account: euro_account)
    eur = create_holding_for_security(security, date: 2.days.ago.to_date, currency: "EUR", account: euro_account)
    create_holding_for_security(security, date: Date.current, currency: "USD", account: euro_account)

    assert_equal [ usd.id, eur.id ].sort, described_query([ @account.id, euro_account.id ]).pluck(:id).sort
  end

  test "keeps each manual security's latest row even when their dates differ" do
    recent = create_holding("AAPL", date: Date.current)
    long_ago = create_holding("MSFT", date: 400.days.ago.to_date)

    assert_equal [ recent.id, long_ago.id ].sort, described_query.pluck(:id).sort
  end

  test "covers only the requested accounts" do
    linked_account = create_manual_account
    linked = create_holding_for_security(
      Security.create!(ticker: "AAPL", name: "Apple"),
      date: Date.current, account: linked_account, account_provider: link_provider(linked_account)
    )
    manual = create_holding("MSFT", date: Date.current)

    assert_equal [ manual.id ], described_query([ @account.id ]).pluck(:id)
    assert_equal [ linked.id ], described_query([ linked_account.id ]).pluck(:id)
    assert_empty described_query([]).pluck(:id)
  end

  private
    # Defaults to the setup account.
    def described_query(account_ids = [ @account.id ])
      Holding::CurrentForInvestmentAccounts.new(account_ids).relation
    end

    # Links the account to a provider of its own.
    def link_provider(account)
      item = @family.coinstats_items.create!(name: "CoinStats", api_key: "test-key")
      AccountProvider.create!(
        account: account,
        provider: item.coinstats_accounts.create!(name: "Brokerage", currency: account.currency)
      )
    end

    # An investment account with no provider link.
    def create_manual_account(currency: "USD")
      @family.accounts.create!(
        name: "Manual investment",
        balance: 1000,
        currency: currency,
        accountable: Investment.new
      )
    end

    # Creates a new security for ticker, then a holding of it.
    def create_holding(ticker, date:, account_provider: nil)
      security = Security.create!(ticker: ticker, name: ticker)
      create_holding_for_security(security, date: date, account_provider: account_provider)
    end

    # Holding priced at 100, so amount = qty * 100.
    def create_holding_for_security(security, date:, qty: 1, currency: "USD", account: @account, account_provider: nil)
      account.holdings.create!(
        security: security,
        date: date,
        qty: qty,
        price: 100,
        amount: qty * 100,
        currency: currency,
        account_provider: account_provider
      )
    end
end
