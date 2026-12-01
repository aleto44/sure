require "test_helper"

class Family::VenmoFundingMatchableTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @bank = accounts(:depository)

    item = PlaidItem.create!(family: @family, plaid_id: "item_venmo", access_token: "token_venmo",
                             name: "Venmo - Personal", institution_id: "ins_132083")
    plaid_account = PlaidAccount.create!(plaid_item: item, plaid_id: "acc_venmo", name: "Personal Profile",
                                         plaid_type: "depository", plaid_subtype: "checking", currency: "USD", current_balance: 20)
    @venmo = @family.accounts.create!(owner: users(:family_admin), name: "Personal Profile", balance: 20, currency: "USD",
                                      accountable: Depository.new, status: "active")
    AccountProvider.create!(account: @venmo, provider: plaid_account)
  end

  test "pairs a bank-funded Venmo payment with its bank row" do
    category = categories(:food_and_drink)
    payment = create_transaction(account: @venmo, date: Date.new(2026, 11, 1), amount: 66, name: "Ryan \"Climbing\"")
    bank = create_transaction(account: @bank, date: Date.new(2026, 11, 2), amount: 66, category: category,
                              name: "VENMO PAYMENT 261101 1054162156612")

    assert_difference -> { Transfer.count } => 1, -> { @venmo.entries.count } => 1 do
      @family.match_venmo_funding!
    end

    top_up = @venmo.entries.order(:created_at).last
    assert_equal(-66, top_up.amount)
    assert_equal payment.date, top_up.date
    transfer = Transfer.find_by!(inflow_transaction: top_up.entryable)
    assert transfer.confirmed?
    assert_equal bank.entryable, transfer.outflow_transaction
    assert_equal "funds_movement", bank.reload.entryable.kind
    assert_nil bank.entryable.category
    assert_equal category, payment.reload.entryable.category
    assert payment.entryable.locked?(:category_id)
  end

  test "leaves payments from the Venmo balance and unrelated bank rows alone" do
    create_transaction(account: @venmo, date: Date.new(2026, 11, 11), amount: 21.25, name: "Dennis \"Bonjohn\"")
    create_transaction(account: @bank, date: Date.new(2026, 11, 11), amount: 21.25, name: "GROCERY STORE")
    create_transaction(account: @bank, date: Date.new(2026, 11, 20), amount: 21.25, name: "VENMO PAYMENT 261120")

    assert_no_difference -> { Transfer.count } do
      @family.match_venmo_funding!
    end
  end

  test "is idempotent and respects a deleted match" do
    create_transaction(account: @venmo, date: Date.new(2026, 11, 1), amount: 66, name: "Ryan")
    bank = create_transaction(account: @bank, date: Date.new(2026, 11, 1), amount: 66, name: "VENMO PAYMENT 261101")

    @family.match_venmo_funding!
    assert_no_difference -> { Transfer.count } do
      @family.match_venmo_funding!
    end

    Transfer.find_by!(outflow_transaction: bank.entryable).destroy!
    assert_difference -> { @venmo.entries.count } => -1 do
      @family.match_venmo_funding!
    end
    assert_equal "standard", bank.reload.entryable.kind
    assert bank.entryable.extra["venmo_funding_skip"]
  end

  test "confirms Sure's pending cash-out transfers" do
    cashout = create_transaction(account: @venmo, date: Date.new(2026, 9, 15), amount: 100, name: "Standard transfer")
    deposit = create_transaction(account: @bank, date: Date.new(2026, 9, 15), amount: -100, name: "VENMO CASHOUT 260915")
    transfer = Transfer.create!(inflow_transaction: deposit.entryable, outflow_transaction: cashout.entryable, status: "pending")

    @family.match_venmo_funding!

    assert transfer.reload.confirmed?
    assert_equal "funds_movement", cashout.reload.entryable.kind
  end
end
