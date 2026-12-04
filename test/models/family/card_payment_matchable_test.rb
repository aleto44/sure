require "test_helper"

class Family::CardPaymentMatchableTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @bank = accounts(:depository)
    @card = accounts(:credit_card)
    @loan_payments = @family.categories.create!(name: "Card payments (provider)", color: "#6471eb")
  end

  test "confirms the suggested transfer between a bank withdrawal and a card payment" do
    payment = card_payment(amount: -250, date: Date.new(2026, 11, 3))
    bank = create_transaction(account: @bank, date: Date.new(2026, 11, 6), amount: 250, name: "CARD CO AUTOPAY",
                              category: @loan_payments)
    transfer = Transfer.create!(inflow_transaction: payment.entryable, outflow_transaction: bank.entryable, status: "pending")

    @family.match_card_payments!

    assert transfer.reload.confirmed?
    assert_equal "funds_movement", payment.reload.entryable.kind
    assert_equal "cc_payment", bank.reload.entryable.kind
    assert_nil payment.entryable.category
    assert_nil bank.entryable.category
  end

  test "keeps a category that was set by hand" do
    payment = card_payment(amount: -80, date: Date.new(2026, 11, 3))
    payment.entryable.lock_attr!(:category_id)
    bank = create_transaction(account: @bank, date: Date.new(2026, 11, 4), amount: 80, name: "CARD CO AUTOPAY")
    Transfer.create!(inflow_transaction: payment.entryable, outflow_transaction: bank.entryable, status: "pending")

    @family.match_card_payments!

    assert_equal @loan_payments, payment.reload.entryable.category
  end

  test "leaves a suggested pair alone when the card side is a refund" do
    refund = create_transaction(account: @card, date: Date.new(2026, 11, 3), amount: -40, name: "Shoe Store")
    bank = create_transaction(account: @bank, date: Date.new(2026, 11, 4), amount: 40, name: "Some withdrawal")
    transfer = Transfer.create!(inflow_transaction: refund.entryable, outflow_transaction: bank.entryable, status: "pending")

    @family.match_card_payments!

    assert transfer.reload.pending?
    assert_equal "standard", refund.reload.entryable.kind
  end

  test "a card payment waiting for its bank side doesn't count as income" do
    payment = card_payment(amount: -1356.09, date: Date.new(2026, 12, 3))

    @family.match_card_payments!

    assert_equal "funds_movement", payment.reload.entryable.kind
    assert_nil payment.entryable.category
  end

  test "recognises a card payment by Plaid's category whatever its name" do
    payment = create_transaction(account: @card, date: Date.new(2026, 12, 3), amount: -90, name: "ACH CREDIT 1234")
    payment.entryable.update!(extra: { "plaid" => { "category" => Family::CardPaymentMatchable::PLAID_CATEGORY } })

    @family.match_card_payments!

    assert_equal "funds_movement", payment.reload.entryable.kind
  end

  test "leaves refunds and purchases on the card alone" do
    refund = create_transaction(account: @card, date: Date.new(2026, 12, 3), amount: -40, name: "Shoe Store")
    purchase = create_transaction(account: @card, date: Date.new(2026, 12, 3), amount: 40, name: "Payment Processing Co")

    @family.match_card_payments!

    assert_equal "standard", refund.reload.entryable.kind
    assert_equal "standard", purchase.reload.entryable.kind
  end

  test "a parked payment is still paired once its bank side arrives" do
    payment = card_payment(amount: -450.33, date: Date.new(2026, 12, 4))
    @family.match_card_payments!

    bank = create_transaction(account: @bank, date: Date.new(2026, 12, 7), amount: 450.33, name: "CARD CO AUTOPAY")
    @family.auto_match_transfers!
    @family.match_card_payments!

    transfer = Transfer.find_by!(inflow_transaction: payment.entryable)
    assert transfer.confirmed?
    assert_equal bank.entryable, transfer.outflow_transaction
    assert_equal "cc_payment", bank.reload.entryable.kind
  end

  private
    def card_payment(amount:, date:)
      create_transaction(account: @card, date: date, amount: amount, name: "Payment", category: @loan_payments)
    end
end
