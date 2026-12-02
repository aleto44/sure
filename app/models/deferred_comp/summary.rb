# Everything the dashboard widget shows, as of one day.
class DeferredComp::Summary
  Row = Data.define(:grant, :total, :vested, :unvested, :outstanding, :unvested_value, :vested_value, :paid_value, :next_vesting) do
    def percent_vested = total.positive? ? (vested / total * 100).round(1) : 0

    # vesting: some still to come; held: vested options still owned; done: all paid out (or expired).
    def status
      return :done if grant.options? && grant.expired?
      return :vesting if unvested.positive?
      grant.options? && outstanding.positive? ? :held : :done
    end
  end
  Item = Data.define(:date, :grant, :quantity, :value)
  Year = Data.define(:year, :items) do
    def total = items.sum(&:value)
  end
  PricePoint = Data.define(:date, :price, :change_percent)

  attr_reader :family, :on

  def initialize(family, on: Date.current)
    @family = family
    @on = on
  end

  def any?
    grants.any? || prices.any?
  end

  def currency
    family.currency
  end

  def prices
    @prices ||= family.deferred_comp_prices.order(:effective_on).to_a
  end

  def current_price
    @current_price ||= prices.select { |p| p.effective_on <= on }.last
  end

  def previous_price
    idx = prices.index(current_price)
    idx && idx.positive? ? prices[idx - 1] : nil
  end

  def price_change_percent
    return nil unless current_price && previous_price && previous_price.price.positive?
    ((current_price.price - previous_price.price) / previous_price.price * 100).round(1)
  end

  def price
    current_price&.price || 0.to_d
  end

  # The price in effect on a day: what units vesting then paid out at.
  def price_on(date)
    prices.select { |p| p.effective_on <= date }.last&.price || 0.to_d
  end

  # Grants still vesting (soonest first), then options held, then the ones fully paid out.
  def rows_by_status
    order = { vesting: 0, held: 1, done: 2 }
    rows.sort_by { |r| [ order[r.status], r.next_vesting&.vests_on || Date.new(9999), -r.grant.granted_on.jd ] }.group_by(&:status)
  end

  def grants
    @grants ||= family.deferred_comp_grants.includes(:vestings).ordered.to_a
  end

  def rows
    @rows ||= grants.map do |g|
      per = g.value_per(price)
      vested_value = g.options? ? g.outstanding(on) * per : nil
      vested_rows = g.vestings.select { |v| v.vested?(on) }
      paid_value = g.options? ? nil : vested_rows.sum { |v| v.quantity * g.value_per(price_on(v.vests_on)) }
      Row.new(grant: g, total: g.total, vested: g.vested(on), unvested: g.unvested(on), outstanding: (g.outstanding(on) if g.options?),
              unvested_value: g.unvested(on) * per, vested_value: vested_value, paid_value: paid_value,
              next_vesting: g.vestings.reject { |v| v.vested?(on) }.min_by(&:vests_on))
    end
  end

  # Counts in net worth: vested options not yet exercised, above their strike.
  def vested_options_value
    rows.select { |r| r.grant.options? }.sum(&:vested_value)
  end

  def unvested_value(kind = nil)
    rows.select { |r| kind.nil? || r.grant.kind == kind }.sum(&:unvested_value)
  end

  # Future vestings, one line per grant and date, valued at today's price,
  # grouped by year.
  def years
    @years ||= grants.flat_map { |g| g.vestings.select { |v| v.vests_on > on }.map { |v| Item.new(date: v.vests_on, grant: g, quantity: v.quantity, value: v.quantity * g.value_per(price)) } }
      .sort_by { |i| [ i.date, DeferredComp::Grant::KINDS.index(i.grant.kind) ] }
      .group_by { |i| i.date.year }
      .map { |year, items| Year.new(year: year, items: items) }
  end

  # Each price with its change from the one before, oldest first.
  def price_points
    prices.each_with_index.map do |p, i|
      before = i.positive? ? prices[i - 1].price : nil
      change = before&.positive? ? ((p.price - before) / before * 100).round(1) : nil
      PricePoint.new(date: p.effective_on, price: p.price, change_percent: change)
    end
  end

  def next_vesting
    grants.flat_map(&:vestings).select { |v| v.vests_on > on }.min_by(&:vests_on)
  end

  def next_vesting_value
    nv = next_vesting or return nil
    grants.sum { |g| g.vestings.select { |v| v.vests_on == nv.vests_on }.sum { |v| v.quantity * g.value_per(price) } }
  end
end
