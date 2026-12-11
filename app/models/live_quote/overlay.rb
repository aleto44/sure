# Shows a family's live quotes over its current provider holdings, in memory
# only: the provider's rows are never written, and every holding a quote is
# applied to becomes read-only. One overlay per family per request (Current),
# so the sidebar, net worth and investment views agree.
class LiveQuote::Overlay
  # Quotes older than this can't be newer than a provider update anyway.
  MAX_AGE = 5.days

  # Takes a family or its id; an id loads the family only once per request.
  def self.for(family_or_id)
    id = family_or_id.is_a?(Family) ? family_or_id.id : family_or_id
    overlays = (Current.live_quote_overlays ||= {})
    overlays[id] ||= new(family_or_id.is_a?(Family) ? family_or_id : Family.find(id))
  end

  def initialize(family)
    @family = family
  end

  # The holdings, with any newer quote applied (an Array).
  def apply(holdings)
    holdings = holdings.to_a
    return holdings unless active?

    holdings.each do |holding|
      quote = quotes[holding.security_id]
      holding.apply_live_quote(quote) if quote&.applies_to?(holding)
    end
  end

  # How much the applied quotes change an account's value, in its currency.
  def balance_adjustment(account)
    return 0 unless active?

    adjustments.fetch(account.id, 0)
  end

  # When the newest applied quote was taken, or nil when none applies.
  def as_of
    return unless active?

    quoted_holdings.map { |holding| holding.live_quote.quoted_at }.max
  end

  private
    attr_reader :family

    def active?
      return @active unless @active.nil?

      @active = family.live_quotes_enabled? && quotes.any?
    end

    def quotes
      @quotes ||= LiveQuote.where(quoted_at: MAX_AGE.ago..).index_by(&:security_id)
    end

    def quoted_holdings
      @quoted_holdings ||= begin
        account_ids = family.accounts.where(accountable_type: %w[Investment Crypto]).pluck(:id)
        apply(Holding::CurrentForInvestmentAccounts.new(account_ids).relation).select(&:live_quote)
      end
    end

    def adjustments
      @adjustments ||= quoted_holdings.group_by(&:account_id).transform_values do |holdings|
        holdings.sum(&:live_quote_adjustment)
      end
    end
end
