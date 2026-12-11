# Venmo payments paid for by a bank account (this fork only).
#
# When a Venmo payment is bigger than the Venmo balance, Venmo pulls the money from the linked bank. The bank's feed
# then has a "VENMO PAYMENT" and Venmo's feed (through Plaid) has the payment itself, but not the top-up from the bank
# that paid for it. Left alone, the payment counts as spending twice, and Venmo's balance history (worked out
# backwards from today's balance) drifts upward by every bank-funded payment.
#
# After each family sync this pairs each such Venmo payment with its bank row: it adds the missing top-up to the
# Venmo account and records bank -> Venmo as a confirmed transfer. The spending is then counted once, on the Venmo
# side, which has the person and the note. A bank category (from the Simplifi import) moves to the Venmo payment.
#
# It also confirms the transfers Sure's own matcher suggests between a Venmo cash-out ("Standard transfer" /
# "Instant transfer") and the bank's "VENMO CASHOUT", which Sure leaves pending.
#
# Undoing one: delete the transfer in the app. The next sync removes the top-up it belonged to and leaves that pair
# alone from then on (the bank transaction's extra["venmo_funding_skip"]).
module Family::VenmoFundingMatchable
  VENMO_INSTITUTION_IDS = %w[ins_132083].freeze # Plaid's "Venmo - Personal"
  BANK_DAYS_BEFORE = 1  # the bank can post the day before Venmo dates the payment...
  BANK_DAYS_AFTER = 4   # ...or a few days after
  TOP_UP_SOURCE = "venmo_funding"
  CASHOUT_NAME = /\A(standard|instant) transfer/i

  def match_venmo_funding!
    venmo = venmo_accounts.to_a
    return if venmo.empty?

    changed = Set.new
    Transfer.transaction do
      changed.merge(remove_orphaned_venmo_top_ups(venmo))
      venmo.each { |account| changed << account if pair_bank_funded_venmo_payments(account).positive? }
      confirm_venmo_cashouts(venmo)
    end

    changed.each do |account|
      Balance::Materializer.new(account, strategy: account.linked? ? :reverse : :forward).materialize_balances
    end
  end

  def venmo_accounts
    venmo_plaid_accounts = PlaidAccount.joins(:plaid_item)
      .where(plaid_items: { family_id: id, institution_id: VENMO_INSTITUTION_IDS })
    accounts.joins(:account_providers)
      .where(account_providers: { provider_type: "PlaidAccount", provider_id: venmo_plaid_accounts.select(:id) })
      .distinct
  end

  private
    def pair_bank_funded_venmo_payments(venmo_account)
      used_bank_ids = Set.new
      paired = 0

      unmatched_transactions(Entry.where(account: venmo_account).excluding_scheduled.where("entries.amount > 0"))
        .where.not("entries.name ~* ?", CASHOUT_NAME.source)
        .order("entries.date", "entries.created_at")
        .each do |payment|
          bank = bank_funding_candidates(payment, venmo_account).find { |entry| !used_bank_ids.include?(entry.id) }
          next unless bank

          used_bank_ids << bank.id
          pair_venmo_top_up!(payment, bank, venmo_account)
          paired += 1
        end

      paired
    end

    # Bank rows that look like Venmo pulling this payment's amount: same amount and currency, close in date,
    # not a cash-out, and not already part of a transfer.
    def bank_funding_candidates(payment, venmo_account)
      scope = Entry.joins(:account)
        .where(accounts: { family_id: id, status: %w[active draft] })
        .where.not(account_id: venmo_accounts.select(:id))
        .where(amount: payment.amount, currency: payment.currency)
        .where(date: (payment.date - BANK_DAYS_BEFORE)..(payment.date + BANK_DAYS_AFTER))
        .where("entries.name ILIKE ?", "%venmo%")
        .where.not("entries.name ILIKE ?", "%cashout%")
      unmatched_transactions(scope)
        .where("transactions.extra->>'venmo_funding_skip' IS NULL")
        .order(Arel.sql("abs(entries.date - #{Entry.connection.quote(payment.date)}::date)"), "entries.date")
    end

    def unmatched_transactions(entries)
      entries.where(entryable_type: "Transaction", excluded: false)
        .joins("JOIN transactions ON transactions.id = entries.entryable_id")
        .where(transactions: { kind: "standard" })
        .where("NOT EXISTS (SELECT 1 FROM transfers t WHERE t.inflow_transaction_id = transactions.id OR t.outflow_transaction_id = transactions.id)")
    end

    def pair_venmo_top_up!(payment, bank, venmo_account)
      bank_transaction = bank.entryable
      payment_transaction = payment.entryable

      top_up = venmo_account.entries.create!(
        date: payment.date,
        amount: -payment.amount,
        currency: payment.currency,
        name: "Top-up from #{bank.account.name}",
        notes: "Added by Money: Venmo paid \"#{payment.name}\" with money from #{bank.account.name} " \
               "(#{bank.date}, \"#{bank.name}\"), which Venmo's feed doesn't show.",
        entryable: Transaction.new(kind: "funds_movement", extra: { "source" => TOP_UP_SOURCE, "bank_transaction_id" => bank_transaction.id })
      )

      if payment_transaction.category_id.blank? && bank_transaction.category_id.present?
        payment_transaction.update!(category_id: bank_transaction.category_id)
        payment_transaction.lock_attr!(:category_id)
      end

      Transfer.create!(inflow_transaction: top_up.entryable, outflow_transaction: bank_transaction, status: "confirmed")
      bank_transaction.update!(kind: Transfer.kind_for_account(venmo_account, from_account: bank.account), category_id: nil)
    end

    # A top-up whose transfer was deleted (the user undid the match) has no reason to exist; remember the pair so
    # it isn't made again.
    def remove_orphaned_venmo_top_ups(venmo)
      Entry.where(account: venmo, entryable_type: "Transaction")
        .joins("JOIN transactions ON transactions.id = entries.entryable_id")
        .where("transactions.extra->>'source' = ?", TOP_UP_SOURCE)
        .where("NOT EXISTS (SELECT 1 FROM transfers t WHERE t.inflow_transaction_id = transactions.id)")
        .map do |top_up|
          bank_id = top_up.entryable.extra["bank_transaction_id"]
          if (bank_transaction = Transaction.find_by(id: bank_id))
            bank_transaction.update!(extra: bank_transaction.extra.merge("venmo_funding_skip" => true))
          end
          top_up.destroy!
          top_up.account
        end
    end

    def confirm_venmo_cashouts(venmo)
      venmo_ids = venmo.map(&:id)
      Transfer.where(status: "pending").includes(inflow_transaction: :entry, outflow_transaction: :entry).find_each do |transfer|
        out_entry = transfer.outflow_transaction&.entry
        in_entry = transfer.inflow_transaction&.entry
        next unless out_entry && in_entry
        next unless venmo_ids.include?(out_entry.account_id) && out_entry.name.match?(CASHOUT_NAME)
        next unless in_entry.name.match?(/venmo/i) && in_entry.name.match?(/cashout/i)

        transfer.confirm!
      end
    end
end
