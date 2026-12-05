# What the Retire page starts from (this fork only): today's balances grouped the way the projection treats them,
# and the last twelve months' take-home pay and spending as suggestions. The projection itself runs in the browser
# (retirement_controller.js); a user's own settings are kept in families.retirement_plan and win over these.
class Retirement::Baseline
  # How each investment subtype's tax treatment maps onto the projection's buckets.
  BUCKETS = {
    taxable: :brokerage,
    tax_deferred: :traditional,
    tax_exempt: :roth
  }.freeze

  def initialize(family, user: nil, on: Date.current)
    @family = family
    @user = user
    @on = on
  end

  def to_h
    {
      brokerage: brokerage_balance.round,
      brokerage_basis: brokerage_basis.round,
      roth: bucket_total(:roth).round,
      roth_contributions: roth_history[:contributions].round,
      roth_conversions: roth_history[:conversions],
      traditional: bucket_total(:traditional).round,
      hsa: hsa_balance.round,
      take_home: take_home.round,
      expenses: expenses.round,
      payouts: payouts,
      year: on.year
    }
  end

  private
    attr_reader :family, :user, :on

    def accounts
      @accounts ||= family.accounts.where(status: %w[active draft]).includes(:accountable).to_a
    end

    def investments
      accounts.select { |a| a.accountable_type == "Investment" }
    end

    def bucket_for(account)
      return :hsa if account.accountable.subtype == "hsa"

      treatment = Investment::SUBTYPES.dig(account.accountable.subtype, :tax_treatment)
      BUCKETS[treatment] || (treatment.nil? ? :brokerage : nil)
    end

    def bucket_accounts(bucket)
      investments.select { |a| bucket_for(a) == bucket }
    end

    def bucket_total(bucket)
      bucket_accounts(bucket).sum { |a| a.balance.to_d }
    end

    def hsa_balance
      bucket_total(:hsa)
    end

    # Taxable investments plus cash and crypto: everything spendable without an account's tax rules.
    def cash_like
      accounts.select { |a| a.accountable_type.in?(%w[Depository Crypto]) }
    end

    def brokerage_balance
      bucket_total(:brokerage) + cash_like.sum { |a| a.balance.to_d }
    end

    # What was paid for the taxable holdings (the provider's or the trades' cost basis), plus cash at face value.
    # A holding without a cost basis counts at its value, so no gain is assumed for it.
    def brokerage_basis
      holdings_basis = bucket_accounts(:brokerage).sum do |account|
        holdings = account.current_holdings.to_a
        held = holdings.sum { |h| h.cost_basis.present? ? h.cost_basis.to_d * h.qty.to_d : h.amount.to_d }
        held + (account.balance.to_d - holdings.sum { |h| h.amount.to_d })
      end
      holdings_basis + cash_like.sum { |a| a.balance.to_d }
    end

    # Roth money that can come out early: contributions any time, each conversion five years after its year.
    # Money in from a tax-deferred account (cash or shares) is a conversion; any other money in is a contribution,
    # and shares moved out (a recharacterization) reduce the contributions.
    def roth_history
      @roth_history ||= begin
        contributions = 0.to_d
        conversions = Hash.new(0.to_d)
        traditional_ids = accounts.select { |a| a.accountable_type == "Investment" && bucket_for(a) == :traditional }.map(&:id)

        bucket_accounts(:roth).each do |account|
          account.entries.where(entryable_type: "Transaction").where("entries.amount < 0").includes(:entryable).find_each do |entry|
            transaction = entry.entryable
            next unless transaction.kind.in?(Transaction::TRANSFER_KINDS)

            from = transaction.transfer&.outflow_transaction&.entry&.account_id
            if from && traditional_ids.include?(from)
              conversions[entry.date.year] += -entry.amount
            else
              contributions += -entry.amount
            end
          end

          account.entries.where(entryable_type: "Trade").includes(:entryable).find_each do |entry|
            trade = entry.entryable
            next unless trade.investment_activity_label == "Transfer" && entry.amount.zero?

            value = trade.qty.to_d.abs * trade.price.to_d
            trade.qty.positive? ? conversions[entry.date.year] += value : contributions -= value
          end
        end

        {
          contributions: [ contributions, 0 ].max,
          conversions: conversions.sort.map { |year, amount| { year: year, amount: amount.round } }
        }
      end
    end

    def last_year
      @last_year ||= Period.custom(start_date: on - 1.year + 1.day, end_date: on)
    end

    def income_statement
      @income_statement ||= family.income_statement(user: user)
    end

    # Money in to everyday (non-investment) accounts over the last year: pay after taxes and payroll deductions.
    def take_home
      income_statement.income_totals(period: last_year).total.to_d - investment_income
    end

    def investment_income
      ids = investments.map(&:id)
      return 0.to_d if ids.empty?

      Entry.where(account_id: ids, entryable_type: "Transaction", excluded: false, date: last_year.start_date..last_year.end_date)
        .joins("JOIN transactions ON transactions.id = entries.entryable_id")
        .where(transactions: { kind: "standard" })
        .where("entries.amount < 0")
        .sum("-entries.amount")
    end

    def expenses
      income_statement.expense_totals(period: last_year).total.to_d
    end

    # Deferred pay still to come (deferred cash and units, valued at today's price), by year and before tax.
    # Options aren't included: they're worth something only if exercised.
    def payouts
      summary = DeferredComp::Summary.new(family, on: on)
      return [] unless summary.any?

      summary.years.filter_map do |year|
        amount = year.items.reject { |i| i.grant.options? }.sum(&:value)
        { year: year.year, amount: amount.round } if amount.positive?
      end
    rescue StandardError => e
      Rails.logger.warn("Retirement baseline: deferred comp skipped (#{e.class}: #{e.message})")
      []
    end
end
