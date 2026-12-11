# What the Retire page starts from (this fork only), read from the family's own data: today's balances grouped the
# way the projection treats them (with what each account holds), dividend and interest yields, pay and bonus history,
# contributions, and spending by category. The projection itself runs in the browser (utils/retirement_projection.js);
# a user's own settings are kept in families.retirement_plan and win over these.
class Retirement::Baseline
  # How each investment subtype's tax treatment maps onto the projection's buckets.
  BUCKETS = {
    taxable: :brokerage,
    tax_deferred: :traditional,
    tax_exempt: :roth
  }.freeze

  # Paychecks within this share of the typical one are regular pay; the rest is bonus or deferred pay coming due.
  REGULAR_PAY_BAND = 0.35
  ASSUMED_INFLATION = 3
  # A deposit this many days after a deferred-pay vesting date is that vesting being paid.
  PAYOUT_LAG_DAYS = 0..21
  # The subcategory holding rent: buying a home replaces it.
  RENT_CATEGORY = /\Arent\z/i

  # Expense categories left out of spending: the projection works out taxes itself.
  TAX_CATEGORY = /\btax(es)?\b/i

  # Funds and ETFs that hold bonds or cash, by ticker, for securities without an asset class from the provider.
  BOND_TICKERS = %w[
    AGG BND BNDX BIV BLV BSV EDV GOVT HYG IEF IEI IGIB JNK LQD MBB MUB SCHO SCHP SCHR SCHZ SHY SPAB TIP TLT VCIT VCLT
    VCSH VGIT VGLT VGSH VMBS VTEB VTIP VWOB BOND PHK PTY PDI FBND FXNAX VBTLX VBMFX VBIRX VFSTX VWEHX VWITX VTABX
  ].freeze
  CASH_TICKERS = %w[VMFXX VUSXX VMRXX SPAXX FDRXX FZFXX SWVXX SNVXX SNSXX SGOV BIL SHV USFR TFLO].freeze
  BOND_NAME = /\b(bond|treasury|fixed income|municipal|tips|aggregate|high income|high yield|corporate)\b/i
  CASH_NAME = /\b(money market|cash reserves|federal money|treasury money)\b/i
  TARGET_DATE = /\b(target|retirement|lifecycle|freedom)\b.*\b(20\d0)\b/i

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
      hsa: bucket_total(:hsa).round,
      k529_balance: bucket_total(:k529).round,
      allocation: allocation,
      dividend_yield: yields[:dividends],
      interest_yield: yields[:interest],
      take_home: (pay[:regular] || take_home).round,
      bonus_years: pay[:bonus_years],
      raise: pay[:raise],
      pay_years: pay_years,
      paychecks: pay[:paychecks],
      latest_paycheck: pay[:latest]&.round,
      roth_ira: ira_contributions[:total].round,
      hsa_current: inflows_from_everyday(bucket_accounts(:hsa).map(&:id)).round,
      backdoor: ira_contributions[:backdoor],
      taxable_contributions: taxable_contributions.round,
      spending: spending,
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

    def everyday_ids
      accounts.select { |a| a.accountable_type == "Depository" }.map(&:id)
    end

    def bucket_for(account)
      return :hsa if account.accountable.subtype == "hsa"
      return :k529 if account.accountable.subtype == "529_plan"

      treatment = Investment::SUBTYPES.dig(account.accountable.subtype, :tax_treatment)
      BUCKETS[treatment] || (treatment.nil? ? :brokerage : nil)
    end

    def bucket_accounts(bucket)
      investments.select { |a| bucket_for(a) == bucket }
    end

    def bucket_total(bucket)
      bucket_accounts(bucket).sum { |a| a.balance.to_d }
    end

    # Taxable investments plus cash and crypto: everything spendable without an account's tax rules.
    def cash_like
      accounts.select { |a| a.accountable_type.in?(%w[Depository Crypto]) }
    end

    def brokerage_balance
      bucket_total(:brokerage) + cash_like.sum { |a| a.balance.to_d }
    end

    def holdings_for(account)
      @holdings ||= {}
      @holdings[account.id] ||= account.current_holdings.includes(:security).to_a
    end

    # What was paid for the taxable holdings (the provider's or the trades' cost basis), plus cash at face value.
    # A holding without a cost basis counts at its value, so no gain is assumed for it.
    def brokerage_basis
      holdings_basis = bucket_accounts(:brokerage).sum do |account|
        holdings = holdings_for(account)
        held = holdings.sum { |h| h.cost_basis.present? ? h.cost_basis.to_d * h.qty.to_d : h.amount.to_d }
        held + (account.balance.to_d - holdings.sum { |h| h.amount.to_d })
      end
      holdings_basis + cash_like.sum { |a| a.balance.to_d }
    end

    # Each bucket's mix of stocks, bonds and cash, from what its accounts hold (uninvested cash counts as cash).
    def allocation
      buckets = %i[brokerage roth traditional hsa]
      buckets.to_h do |bucket|
        mix = Hash.new(0.to_d)
        bucket_accounts(bucket).each do |account|
          holdings = holdings_for(account)
          holdings.each do |h|
            classify(h.security).each { |asset, share| mix[asset] += h.amount.to_d * share }
          end
          mix[:cash] += [ account.balance.to_d - holdings.sum { |h| h.amount.to_d }, 0 ].max
        end
        mix[:cash] += cash_like.sum { |a| [ a.balance.to_d, 0 ].max } if bucket == :brokerage
        total = mix.values.sum
        shares = total.positive? ? %i[stocks bonds cash].to_h { |k| [ k, (mix[k] / total).round(3).to_f ] } : { stocks: 1.0, bonds: 0.0, cash: 0.0 }
        [ bucket, shares ]
      end
    end

    # Share of a security in stocks, bonds and cash. A target-date fund follows a typical glide path: 90% stocks until
    # 25 years before its date, then down to 50% at the date.
    def classify(security)
      case security.asset_class
      when "fixed_income" then return { bonds: 1 }
      when "liquidity" then return { cash: 1 }
      when "equity", "real_estate", "commodity", "alternative_investment" then return { stocks: 1 }
      end

      ticker = security.ticker.to_s.upcase
      name = security.name.to_s
      return { cash: 1 } if CASH_TICKERS.include?(ticker) || name.match?(CASH_NAME)
      return { bonds: 1 } if BOND_TICKERS.include?(ticker) || name.match?(BOND_NAME)

      if (match = name.match(TARGET_DATE))
        years = match[2].to_i - on.year
        stocks = years >= 25 ? 0.9 : [ 0.5 + 0.4 * years / 25.0, 0.3 ].max
        return { stocks: stocks, bonds: 1 - stocks }
      end

      { stocks: 1 }
    end

    def last_year
      @last_year ||= Period.custom(start_date: on - 1.year + 1.day, end_date: on)
    end

    def income_statement
      @income_statement ||= family.income_statement(user: user)
    end

    # Money in to everyday (non-investment) accounts over the last year: pay after taxes and payroll deductions.
    def take_home
      income_statement.income_totals(period: last_year).total.to_d - investment_income.values.sum
    end

    # Dividends and interest paid into taxable accounts over the last year, split by how they're taxed.
    def investment_income
      @investment_income ||= begin
        rows = Entry.where(account_id: bucket_accounts(:brokerage).map(&:id), entryable_type: "Transaction", excluded: false,
                           date: last_year.start_date..last_year.end_date)
          .joins("JOIN transactions ON transactions.id = entries.entryable_id")
          .where(transactions: { kind: "standard" })
          .where("entries.amount < 0")
          .pluck(:name, Arel.sql("-entries.amount"))
        interest = rows.select { |name, _| name.to_s.match?(/interest|boost|money market/i) }.sum { |_, a| a.to_d }
        { interest: interest, dividends: rows.sum { |_, a| a.to_d } - interest }
      end
    end

    def yields
      balance = brokerage_balance
      return { dividends: 0, interest: 0 } unless balance.positive?

      {
        dividends: (investment_income[:dividends] / balance * 100).round(2).to_f,
        interest: (investment_income[:interest] / balance * 100).round(2).to_f
      }
    end

    # Spending by top-level category, averaged over the last two years (a year when there's less history), taxes left
    # out. Uncategorized spending is its own line.
    def spending
      months = history_months
      period = Period.custom(start_date: on - months.months + 1.day, end_date: on)
      totals = income_statement.expense_totals(period: period)
      scale = 12.0 / months
      rows = totals.category_totals
        .select { |c| c.category.parent_id.nil? && c.total.positive? && !c.category.name.to_s.match?(TAX_CATEGORY) }
        .sort_by { |c| -c.total }
        .map { |c| { name: c.category.name, amount: (c.total.to_d * scale).round } }
      rent = totals.category_totals.find { |c| c.category.parent_id.present? && c.category.name.to_s.match?(RENT_CATEGORY) }
      {
        months: months, categories: rows, last_year: totals_for(last_year),
        rent: rent && { amount: (rent.total.to_d * scale).round, category: rent.category.parent&.name }
      }.compact
    end

    def totals_for(period)
      income_statement.expense_totals(period: period).category_totals
        .select { |c| c.category.parent_id.nil? && !c.category.name.to_s.match?(TAX_CATEGORY) }
        .sum { |c| c.total.to_d }.round
    end

    def history_months
      first = Entry.joins(:account).where(accounts: { family_id: family.id }, entryable_type: "Transaction").minimum(:date)
      first && first <= on - 2.years ? 24 : 12
    end

    # Pay, read from the income category that brought in the most over the last year (the paychecks). Deposits close
    # to the typical paycheck are regular pay, annualized from how often they come; the rest is bonus.
    #
    # The bonus is counted the year it's earned: the cash part, plus whatever was granted as deferred pay that year
    # (before tax; the page applies the tax). Deposits that are deferred pay from earlier years coming due (shortly
    # after a vesting date) are left out: that was an earlier year's bonus, and deferred pay still to come is counted
    # separately (`payouts`). Three 12-month spans, newest first.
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

          cash = rows.select { |d, a| window.cover?(d) && !regular.(a) && !deferred_payout_date?(d) }.sum(&:last)
          { year: window.last.year, cash: cash.round, deferred: deferred_granted(window).round }
        end

        latest = regular_recent.max_by(&:first)
        earlier = latest && rows.select { |d, a| regular.(a) && (d - (latest.first - 2.years)).abs <= 10 }.min_by { |d, _| (d - (latest.first - 2.years)).abs }
        nominal = earlier ? ((latest.last / earlier.last)**0.5 - 1) * 100 : nil

        {
          regular: regular_year,
          paychecks: per_year,
          latest: latest&.last,
          bonus_years: bonus_years,
          raise: nominal && (nominal - ASSUMED_INFLATION).round(1).to_f
        }
      end
    end

    def deferred_summary
      @deferred_summary ||= DeferredComp::Summary.new(family, on: on)
    end

    def deferred_grants
      @deferred_grants ||= deferred_summary.any? ? deferred_summary.grants.reject(&:options?) : []
    rescue StandardError => e
      Rails.logger.warn("Retirement baseline: deferred comp skipped (#{e.class}: #{e.message})")
      @deferred_grants = []
    end

    # Month and day of the vestings that have come due so far, in any year: deferred pay comes due on the same dates
    # each year. (Future dates aren't used: a grant first vesting next March would make every March bonus look like
    # deferred pay.)
    def vesting_days
      @vesting_days ||= deferred_grants.flat_map { |g| g.vestings.select { |v| v.vests_on <= on }.map { |v| [ v.vests_on.month, v.vests_on.day ] } }.uniq
    end

    def deferred_payout_date?(date)
      vesting_days.any? do |month, day|
        vest = Date.new(date.year, month, [ day, Time.days_in_month(month, date.year) ].min)
        PAYOUT_LAG_DAYS.cover?((date - vest).to_i)
      end
    end

    # Deferred pay (cash and units, at that year's price) granted in `window`, before tax.
    def deferred_granted(window)
      deferred_grants.select { |g| window.cover?(g.granted_on) }.sum { |g| g.total * g.value_per(deferred_summary.price_on(g.granted_on)) }
    end

    # Pay (after tax and payroll deductions) per finished calendar year, for the Social Security estimate.
    def pay_years
      pay_entries(years: 40).reject { |d, _| d.year >= on.year }.group_by { |d, _| d.year }
        .map { |year, rows| { year: year, net: rows.sum(&:last).round } }
    end

    def pay_entries(years: 4)
      @pay_entries ||= {}
      @pay_entries[years] ||= pay_entries_since(on - years.years)
    end

    def pay_entries_since(from)
      income = Entry.where(account_id: everyday_ids, entryable_type: "Transaction", excluded: false, date: from..on)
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

    # Money moved from everyday accounts into IRAs over the last year. When it goes into a traditional IRA (to be
    # converted), it's a backdoor Roth: each year's money then waits five years like any conversion.
    def ira_contributions
      @ira_contributions ||= begin
        roth = inflows_from_everyday(investments.select { |a| a.accountable.subtype == "roth_ira" }.map(&:id))
        traditional = inflows_from_everyday(investments.select { |a| a.accountable.subtype == "ira" }.map(&:id))
        { total: roth + traditional, backdoor: traditional > roth }
      end
    end

    def taxable_contributions
      inflows_from_everyday(bucket_accounts(:brokerage).map(&:id))
    end

    def inflows_from_everyday(account_ids)
      return 0.to_d if account_ids.empty?

      Transfer.joins(inflow_transaction: :entry)
        .joins("JOIN entries out_entries ON out_entries.entryable_id = transfers.outflow_transaction_id AND out_entries.entryable_type = 'Transaction'")
        .where(entries: { account_id: account_ids, date: last_year.start_date..last_year.end_date })
        .where(out_entries: { account_id: everyday_ids })
        .sum("-entries.amount").to_d
    end

    # Roth money that can come out early: contributions any time, each conversion five years after its year.
    # Money in from a tax-deferred account (cash or shares) is a conversion; any other money in is a contribution,
    # and shares moved out (a recharacterization) reduce the contributions.
    def roth_history
      @roth_history ||= begin
        contributions = 0.to_d
        conversions = Hash.new(0.to_d)
        traditional_ids = bucket_accounts(:traditional).map(&:id)

        bucket_accounts(:roth).each do |account|
          account.entries.excluding_scheduled.where(entryable_type: "Transaction").where("entries.amount < 0").includes(:entryable).find_each do |entry|
            transaction = entry.entryable
            next unless transaction.kind.in?(Transaction::TRANSFER_KINDS)

            from = transaction.transfer&.outflow_transaction&.entry&.account_id
            if from && traditional_ids.include?(from)
              conversions[entry.date.year] += -entry.amount
            else
              contributions += -entry.amount
            end
          end

          account.entries.excluding_scheduled.where(entryable_type: "Trade").includes(:entryable).find_each do |entry|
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

    # Deferred pay still to come (deferred cash and units, valued at today's price), by year and before tax.
    # Options aren't included: they're worth something only if exercised.
    def payouts
      return [] unless deferred_summary.any?

      deferred_summary.years.filter_map do |year|
        amount = year.items.reject { |i| i.grant.options? }.sum(&:value)
        { year: year.year, amount: amount.round } if amount.positive?
      end
    rescue StandardError => e
      Rails.logger.warn("Retirement baseline: deferred comp skipped (#{e.class}: #{e.message})")
      []
    end
end
