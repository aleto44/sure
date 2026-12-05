# The Retire page (this fork only): a retirement projection that starts from the family's real balances.
class RetirementsController < ApplicationController
  # Settings the page saves. Numbers and flags only, plus the kids' arrival years.
  SCALAR_KEYS = %w[
    age age_year end_age retire_age state_tax state_deduction
    brokerage brokerage_basis roth roth_contributions traditional hsa
    take_home bonus raise k401 k401_match roth_ira backdoor hsa_contribution hsa_employer hsa_cash payouts payout_tax
    health aca medicaid
    kid_cost college college_cost k529_balance k529_contribution k529_until state_529_deduction
    stocks_return bonds_return cash_return inflation retire_stocks glide_years history
    dividend_yield interest_yield withdrawal_rate
    ladder ladder_amount
    ss_amount ss_age ss_shortfall
    purchase_amount purchase_age
    house house_year house_price house_down house_rate house_term house_rent house_tax house_insurance house_upkeep house_closing
    spouse marriage_year spouse_age spouse_income spouse_raise spouse_k401 spouse_match spouse_spending spouse_savings
    spouse_retire_year spouse_health
    view dollars
  ].freeze
  # Per spending category: amount now (a year) and the share kept in retirement.
  CATEGORY_KEYS = %w[spending_now spending_retire].freeze

  def show
    @baseline = Retirement::Baseline.new(Current.family, user: Current.user).to_h
    @plan = Current.family.retirement_plan
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("retirements.show.title"), nil ] ]
  end

  def update
    Current.family.update!(retirement_plan: plan_params)
    head :no_content
  end

  private
    def plan_params
      raw = params.require(:plan).permit(*SCALAR_KEYS, kids: [], **CATEGORY_KEYS.index_with { {} })
      plan = raw.to_h.slice(*SCALAR_KEYS).transform_values { |v| v.is_a?(String) ? v.first(20) : v }
      plan["kids"] = Array(raw[:kids]).first(10).map(&:to_i) if raw.key?(:kids)
      CATEGORY_KEYS.each do |key|
        next unless raw[key].respond_to?(:to_h)

        plan[key] = raw[key].to_h.first(100).to_h { |name, value| [ name.to_s.first(100), value.to_f ] }
      end
      plan
    end
end
