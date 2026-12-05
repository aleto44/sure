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
      take_home: (pay[:regular] || take_home).round,
      bonus: pay[:bonus_average]&.round,
      bonus_years: pay[:bonus_years],
      raise: pay[:raise],
      paychecks: pay[:paychecks],
      latest_paycheck: pay[:latest]&.round,
      roth_ira: ira_contributions.round,
      taxable_contributions: taxable_contributions.round,
      expenses: expenses.round,
      top_expenses: top_expenses,
      payouts: payouts,
      year: on.year
    }.compact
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

    def top_expenses
      income_statement.expense_totals(period: last_year).category_totals
        .select { |c| c.category.parent_id.nil? && c.total.positive? }
        .sort_by { |c| -c.total }.first(4)
        .map { |c| { name: c.category.name, amount: c.total.to_d.round } }
    end

    # Pay, read from the income category that brought in the most over the last year (the paychecks). Deposits close
    # to the typical paycheck are regular pay, annualized from how often they come; the rest is bonus.
    #
    # The bonus is counted the year it's earned: the cash part, plus anything granted as deferred pay that year (after
    # an assumed tax), minus deferred pay from earlier years that came due then (that was an earlier year's bonus, and
    # deferred pay still to come is counted separately, in `payouts`). Averaged over the last three 12-month spans.
    #
    # Raises: the latest regular paycheck against the one two years earlier at the same point in the year (net pay
    # moves with payroll deductions through a year, so only the same pay period compares like with like).
    def pay
      @pay ||= begin
        rows = pay_entries
        return {} if rows.size < 6

        recent = rows.select { |d, _| d > on - 1.year }
        typical = median(recent.map(&:last))
        regular = ->(amount) { (amount - typical).abs <= typical * REGULAR_PAY_BAND }
        regular_recent = recent.select { |_, a| regular.(a) }
        gaps = regular_recent.map(&:first).each_cons(2).map { |a, b| (b - a).to_i }
        per_year = gaps.any? ? (365.0 / median(gaps)).round : regular_recent.size
        regular_year = regular_recent.any? ? regular_recent.sum(&:last) / regular_recent.size * per_year : 0

        windows = (0..2).map { |k| ((on - (k + 1).years + 1.day)..(on - k.years)) }
        bonus_years = windows.filter_map do |window|
          next if rows.none? { |d, _| d <= window.first }

          cash = rows.select { |d, a| window.cover?(d) && !regular.(a) }.sum(&:last)
          { year: window.last.year, amount: (cash + deferred_bonus_net(window)).round }
        end

        latest = regular_recent.max_by(&:first)
        earlier = latest && rows.select { |d, a| regular.(a) && (d - (latest.first - 2.years)).abs <= 10 }.min_by { |d, _| (d - (latest.first - 2.years)).abs }
        nominal = earlier ? ((latest.last / earlier.last)**0.5 - 1) * 100 : nil

        {
          regular: regular_year,
          paychecks: per_year,
          latest: latest&.last,
          bonus_years: bonus_years,
          bonus_average: bonus_years.any? ? bonus_years.sum { |y| y[:amount] } / bonus_years.size.to_d : nil,
          raise: nominal && (nominal - ASSUMED_INFLATION).round(1)
        }
      end
    end

    # Deferred pay granted in `window` (after tax) less deferred pay that came due in it, for cash and units.
    def deferred_bonus_net(window)
      summary = DeferredComp::Summary.new(family, on: on)
      return 0 unless summary.any?

      net = 1 - ASSUMED_PAYOUT_TAX / 100.0
      grants = summary.grants.reject(&:options?)
      granted = grants.select { |g| window.cover?(g.granted_on) }.sum { |g| g.total * g.value_per(summary.price_on(g.granted_on)) }
      paid = grants.sum { |g| g.vestings.select { |v| window.cover?(v.vests_on) }.sum { |v| v.quantity * g.value_per(summary.price_on(v.vests_on)) } }
      (granted - paid) * net
    rescue StandardError => e
      Rails.logger.warn("Retirement baseline: deferred bonus skipped (#{e.class}: #{e.message})")
      0
    end

    REGULAR_PAY_BAND = 0.35
    ASSUMED_INFLATION = 3
    ASSUMED_PAYOUT_TAX = 40

    def pay_entries
      everyday = accounts.select { |a| a.accountable_type == "Depository" }.map(&:id)
      income = Entry.where(account_id: everyday, entryable_type: "Transaction", excluded: false, date: (on - 4.years)..on)
        .joins("JOIN transactions ON transactions.id = entries.entryable_id")
        .where(transactions: { kind: "standard" })
        .where("entries.amount < 0")
        .where.not(transactions: { category_id: nil })
      category_id = income.where(date: last_year.start_date..last_year.end_date)
        .group("transactions.category_id").order(Arel.sql("SUM(-entries.amount) DESC")).limit(1).pluck("transactions.category_id").first
      return [] unless category_id

      income.where(transactions: { category_id: category_id }).order(:date).pluck(:date, Arel.sql("-entries.amount")).map { |d, a| [ d, a.to_d ] }
    end

    def median(values)
      return nil if values.empty?

      sorted = values.sort
      mid = sorted.size / 2
      sorted.size.odd? ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    end

    # Money moved from everyday accounts into IRAs over the last year (Roth contributions, or traditional IRA
    # contributions on their way to a backdoor Roth conversion).
    def ira_contributions
      ira_ids = investments.select { |a| a.accountable.subtype.in?(%w[ira roth_ira]) }.map(&:id)
      inflows_from_everyday(ira_ids)
    end

    def taxable_contributions
      inflows_from_everyday(bucket_accounts(:brokerage).map(&:id))
    end

    def inflows_from_everyday(account_ids)
      return 0.to_d if account_ids.empty?

      everyday = accounts.select { |a| a.accountable_type == "Depository" }.map(&:id)
      Transfer.joins(inflow_transaction: :entry)
        .joins("JOIN entries out_entries ON out_entries.entryable_id = transfers.outflow_transaction_id AND out_entries.entryable_type = 'Transaction'")
        .where(entries: { account_id: account_ids, date: last_year.start_date..last_year.end_date })
        .where(out_entries: { account_id: everyday })
        .sum("-entries.amount").to_d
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
