# Credit card payments (this fork only).
#
# A card payment shows up twice: as money in on the card account and as money out of the bank account that paid it,
# usually a few days apart. Sure's own matcher only suggests the pair (a pending transfer), so until someone confirms
# it by hand the card side counts as income and the bank side as spending, under the provider's "loan payments"
# category.
#
# After each family sync this:
# - confirms the pending transfers Sure suggests between a bank/cash account and a credit card, when the card side is
#   a payment (not a refund of the same amount), so the pair becomes an ordinary card payment;
# - marks card payments still waiting for their bank side as money movement, so they don't count as income in the
#   meantime. Sure's matcher still pairs them when the bank side arrives.
# Either way the provider's category comes off (unless it was set by hand), since a card payment isn't spending.
module Family::CardPaymentMatchable
  # Plaid's detailed category for a credit card payment, kept in the transaction's extra["plaid"]["category"].
  PLAID_CATEGORY = "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT"
  # For card payments imported before the category was kept, or from providers without one.
  PAYMENT_NAME = /\A(?:[\w .'&*-]+ - )?(?:payment|autopay|online payment|mobile payment|payment thank you|thank you for your payment)\b/i
  BANK_ACCOUNT_TYPES = %w[Depository].freeze

  def match_card_payments!
    card_ids = accounts.where(accountable_type: "CreditCard", status: %w[active draft]).pluck(:id)
    return if card_ids.empty?

    Transfer.transaction do
      confirm_card_payment_transfers(card_ids)
      park_unmatched_card_payments(card_ids)
    end
  end

  def card_payment_entry?(entry)
    return false unless entry.amount.negative? && entry.entryable.is_a?(Transaction)

    entry.entryable.extra.dig("plaid", "category") == PLAID_CATEGORY || entry.name.to_s.match?(PAYMENT_NAME)
  end

  private
    def confirm_card_payment_transfers(card_ids)
      Transfer.where(status: "pending").includes(inflow_transaction: { entry: :account }, outflow_transaction: { entry: :account }).find_each do |transfer|
        in_entry = transfer.inflow_transaction&.entry
        out_entry = transfer.outflow_transaction&.entry
        next unless in_entry && out_entry
        next unless card_ids.include?(in_entry.account_id)
        next unless BANK_ACCOUNT_TYPES.include?(out_entry.account.accountable_type)
        next unless in_entry.amount == -out_entry.amount && in_entry.currency == out_entry.currency
        next unless card_payment_entry?(in_entry)

        transfer.confirm!
        [ transfer.inflow_transaction, transfer.outflow_transaction ].each { |t| clear_provider_category(t) }
      end
    end

    def park_unmatched_card_payments(card_ids)
      Entry.where(account_id: card_ids, entryable_type: "Transaction", excluded: false).excluding_scheduled
        .where("entries.amount < 0")
        .joins("JOIN transactions ON transactions.id = entries.entryable_id")
        .where(transactions: { kind: "standard" })
        .where("NOT EXISTS (SELECT 1 FROM transfers t WHERE t.inflow_transaction_id = transactions.id OR t.outflow_transaction_id = transactions.id)")
        .includes(:entryable)
        .find_each do |entry|
          next unless card_payment_entry?(entry)

          entry.entryable.update!(kind: "funds_movement")
          clear_provider_category(entry.entryable)
        end
    end

    def clear_provider_category(transaction)
      return if transaction.category_id.blank? || transaction.locked?(:category_id)

      transaction.update!(category_id: nil)
    end
end
