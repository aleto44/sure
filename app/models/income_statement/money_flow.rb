# The dashboard's "Money In / Out" widget: income and expenses per calendar
# month across a period (the dashboard's time range), and the categories behind
# a period's totals.
#
# Months at either end of the period are clipped to it, so the bars add up to
# the period's totals. `account_ids` narrows everything to those accounts (nil:
# every account the income statement covers).
class IncomeStatement::MoneyFlow
  Bar = Data.define(:start_date, :end_date, :income, :expense, :partial)
  CategoryRow = Data.define(:category, :total, :weight)
  Summary = Data.define(:period, :income, :expense, :income_categories, :expense_categories, :months) do
    def net = income - expense
  end

  attr_reader :period, :account_ids

  def initialize(income_statement, period:, account_ids: nil)
    @income_statement = income_statement
    @period = period
    @account_ids = account_ids.presence
  end

  def bars
    @bars ||= months.map do |month_start|
      start_date = [ month_start, period.start_date ].max
      end_date = [ month_start.end_of_month, period.end_date, Date.current ].min
      totals = @income_statement.totals_for(Period.custom(start_date: start_date, end_date: end_date), account_ids: account_ids)

      Bar.new(
        start_date: start_date,
        end_date: end_date,
        income: totals.income_money,
        expense: totals.expense_money,
        partial: start_date != month_start || end_date != month_start.end_of_month
      )
    end
  end

  # Totals and their categories (top level, largest first) for `for_period`,
  # which defaults to the whole period.
  def summary(for_period = period)
    statement = scoped_statement
    income = statement.income_totals(period: for_period)
    expense = statement.expense_totals(period: for_period)

    Summary.new(
      period: for_period,
      income: Money.new(income.total, currency),
      expense: Money.new(expense.total, currency),
      income_categories: category_rows(income),
      expense_categories: category_rows(expense),
      months: month_count(for_period)
    )
  end

  private
    def currency
      @income_statement.family.currency
    end

    def months
      first = period.start_date.beginning_of_month
      last = [ period.end_date, Date.current ].min.beginning_of_month
      return [] if last < first

      Enumerator.produce(first) { |month| month.next_month }.take_while { |month| month <= last }
    end

    def month_count(for_period)
      (for_period.end_date.year * 12 + for_period.end_date.month) - (for_period.start_date.year * 12 + for_period.start_date.month) + 1
    end

    def scoped_statement
      return @income_statement unless account_ids

      @scoped_statement ||= IncomeStatement.new(
        @income_statement.family,
        user: @income_statement.user,
        accounts: @income_statement.eligible_accounts.where(id: account_ids)
      )
    end

    def category_rows(period_total)
      period_total.category_totals
        .reject { |ct| ct.category.subcategory? || ct.total.zero? }
        .sort_by { |ct| -ct.total }
        .map { |ct| CategoryRow.new(category: ct.category, total: Money.new(ct.total, currency), weight: ct.weight) }
    end
end
