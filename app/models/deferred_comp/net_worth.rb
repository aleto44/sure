# Vested options that haven't been exercised are worth (price - strike) each
# today, so they belong in net worth. They live in one asset account the app
# keeps at that value; unvested awards and deferred cash stay out of net worth
# until they pay (units and deferred cash are paid through payroll as they vest).
class DeferredComp::NetWorth
  attr_reader :family

  def initialize(family)
    @family = family
  end

  def value(on = Date.current)
    price = family.deferred_comp_prices.where(effective_on: ..on).order(:effective_on).last&.price
    return 0.to_d unless price

    family.deferred_comp_grants.where(kind: "options").includes(:vestings).sum do |grant|
      grant.outstanding(on) * grant.value_per(price)
    end.round(2)
  end

  def sync
    target = value
    account = family.reload.deferred_comp_account

    if account.nil?
      return if target.zero?

      account = family.accounts.create_and_sync(
        { name: I18n.t("deferred_comp.account_name"), balance: target, currency: family.currency,
          accountable_type: "OtherAsset", accountable_attributes: {} },
        opening_balance_date: Date.current
      )
      family.update_column(:deferred_comp_account_id, account.id)
    elsif (account.balance.to_d - target).abs >= 0.01
      account.set_current_balance(target)
    end
  rescue StandardError => e
    Rails.logger.error("Deferred comp net worth sync failed for family #{family.id}: #{e.class}: #{e.message}")
    raise if Rails.env.test?
  end
end
