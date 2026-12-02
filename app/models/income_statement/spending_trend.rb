# The dashboard's Spending widget: spending across a period (the dashboard's
# time range) in days, weeks or months depending on its length, each stacked
# by the categories that drove it, against the same-length period before it.
#
# Stacks are top-level categories (a subcategory's spending counts towards its
# parent): the largest TOP_CATEGORIES for the whole period, the rest as
# "Other". `category_ids` is the widget's category filter (nil: everything).
class IncomeStatement::SpendingTrend
  TOP_CATEGORIES = 5
  OTHER_KEY = "other"

  Bucket = Data.define(:start_date, :end_date, :totals, :partial) do
    def total = totals.values.sum(0.to_d)
  end
  Series = Data.define(:key, :category, :total)

  attr_reader :period, :category_ids

  def initialize(income_statement, period:, category_ids: nil)
    @income_statement = income_statement
    @period = period
    @category_ids = category_ids
  end

  # :day up to a month, :week up to about a quarter, :month beyond.
  def interval
    @interval ||= if period.days <= 31 then :day
    elsif period.days <= 92 then :week
    else :month
    end
  end

  # The stacks, largest first, "Other" last (its category is nil).
  def series
    @series ||= begin
      by_top = rows.group_by { |row| top_key(row.category_id) }.transform_values { |rs| rs.sum { |r| r.total.to_d } }
      ranked = by_top.sort_by { |_, total| -total }
      top = ranked.first(TOP_CATEGORIES)
      rest = ranked.drop(TOP_CATEGORIES)

      list = top.map { |key, total| Series.new(key: key, category: category_for(key), total: total) }
      list << Series.new(key: OTHER_KEY, category: nil, total: rest.sum { |_, total| total }) if rest.any?
      list
    end
  end

  # Leading buckets with no spending (a range reaching back before the first
  # transaction) are left out.
  def buckets
    @buckets ||= begin
      series_keys = series.map(&:key)
      by_date = rows.group_by(&:date)
      all = bucket_ranges.map do |start_date, end_date|
        totals = series_keys.index_with { 0.to_d }
        (start_date..end_date).each do |date|
          Array(by_date[date]).each do |row|
            key = top_key(row.category_id)
            key = OTHER_KEY unless totals.key?(key)
            totals[key] += row.total.to_d
          end
        end
        Bucket.new(start_date: start_date, end_date: end_date, totals: totals, partial: partial?(start_date, end_date))
      end
      all.drop_while { |bucket| bucket.total.zero? }
    end
  end

  def total
    @total ||= series.sum(0.to_d, &:total)
  end

  # Average over the whole buckets (a clipped first or last one would drag it
  # down); every bucket when none is whole.
  def average
    whole = buckets.reject(&:partial)
    whole = buckets if whole.empty?
    return 0.to_d if whole.empty?

    whole.sum(0.to_d, &:total) / whole.size
  end

  def previous_period
    @previous_period ||= Period.custom(start_date: period.start_date - period.days, end_date: period.start_date - 1)
  end

  def previous_total
    @previous_total ||= @income_statement.daily_expense_series(period: previous_period, category_ids: category_ids).sum { |day| day.total.to_d }
  end

  # Percentage change from the previous period, nil when it had no spending.
  def change_percent
    return nil if previous_total.zero?

    ((total - previous_total) / previous_total * 100).round(1)
  end

  def currency
    @income_statement.family.currency
  end

  private
    def rows
      @rows ||= @income_statement.daily_expense_rows(period: period, category_ids: category_ids)
    end

    def categories_by_id
      @categories_by_id ||= @income_statement.family.categories.index_by(&:id)
    end

    def top_key(category_id)
      return Category::UNCATEGORIZED_FILTER_VALUE if category_id.nil?

      category = categories_by_id[category_id]
      (category&.parent_id || category_id).to_s
    end

    def category_for(key)
      key == Category::UNCATEGORIZED_FILTER_VALUE ? Category.uncategorized : categories_by_id[key]
    end

    def bucket_ranges
      last = [ period.end_date, Date.current ].min
      return [] if last < period.start_date

      starts = case interval
      when :day then (period.start_date..last).to_a
      when :week then Enumerator.produce(period.start_date.beginning_of_week) { |d| d + 7 }.take_while { |d| d <= last }
      else Enumerator.produce(period.start_date.beginning_of_month) { |d| d.next_month }.take_while { |d| d <= last }
      end

      starts.map do |start|
        finish = case interval
        when :day then start
        when :week then start.end_of_week
        else start.end_of_month
        end
        [ [ start, period.start_date ].max, [ finish, last ].min ]
      end
    end

    def partial?(start_date, end_date)
      case interval
      when :day then false
      when :week then start_date != start_date.beginning_of_week || end_date != start_date.end_of_week
      else start_date != start_date.beginning_of_month || end_date != start_date.end_of_month
      end
    end
end
