# The Retire page (this fork only): a retirement projection that starts from the family's real balances.
class RetirementsController < ApplicationController
  # Settings the page saves. Numbers and flags only, plus the kids' arrival years.
  SCALAR_KEYS = %w[
    age end_age retire_age filing state_tax
    brokerage brokerage_basis roth roth_contributions traditional hsa
    age_year take_home bonus k401 roth_ira hsa_contribution raise
    expenses retire_spending health
    kid_cost college college_cost
    return_working return_retired inflation volatility withdrawal_rate
    ladder ladder_amount
    ss_amount ss_age
    purchase_amount purchase_age
    payouts payout_tax
    view dollars
  ].freeze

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
      raw = params.require(:plan).permit(*SCALAR_KEYS, kids: [])
      plan = raw.to_h.slice(*SCALAR_KEYS).transform_values { |v| v.is_a?(String) ? v.first(20) : v }
      plan["kids"] = Array(raw[:kids]).first(10).map(&:to_i) if raw.key?(:kids)
      plan
    end
end
