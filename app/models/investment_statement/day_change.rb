# Each current holding's change on its latest trading day: its value now
# against the same quantity at the previous close. Only for securities with
# recorded closes (stocks, ETFs and the like), and only when the holding's
# price is newer than the last close; an account that reports late gets none
# rather than an old day's move.
class InvestmentStatement::DayChange
  Change = Data.define(:amount, :previous)

  # A missing close older than this means there's no history to compare with.
  MAX_GAP_DAYS = 5

  def initialize(holdings)
    @holdings = holdings.to_a
  end

  def for(holding)
    return nil if holding.qty.to_d.zero?

    session = trading_day(holding.date)
    closes = closes_by_security[holding.security_id]
    return nil if closes.blank? || closes.first.date > session

    previous = closes.find { |c| c.date < session }
    return nil unless previous && (session - previous.date) <= MAX_GAP_DAYS
    return nil unless previous.currency == holding.currency

    previous_value = holding.qty * previous.price
    Change.new(amount: holding.amount - previous_value, previous: previous_value)
  end

  private
    attr_reader :holdings

    # A price dated on a weekend is Friday's.
    def trading_day(date)
      return date - 1 if date.saturday?
      return date - 2 if date.sunday?
      date
    end

    def closes_by_security
      @closes_by_security ||= MarketClose
        .where(security_id: holdings.map(&:security_id).uniq)
        .where(date: (holdings.map(&:date).min - MAX_GAP_DAYS - 3)..)
        .order(date: :desc)
        .group_by(&:security_id)
    end
end
