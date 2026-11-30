# laptop-server: Plaid's investment prices are refreshed through the trading day, but the daily family sync runs
# before the market opens, so values and gains lagged a day behind the brokerages. This refreshes every Plaid
# connection that holds an investment account, hourly in market hours and once after the close
# (config/schedule.yml).
class SyncInvestmentItemsJob < ApplicationJob
  queue_as :scheduled
  sidekiq_options lock: :until_executed, on_conflict: :log

  def perform
    PlaidItem.joins(:plaid_accounts).where(plaid_accounts: { plaid_type: "investment" })
      .where.not(status: :requires_update).distinct.find_each do |item|
      item.sync_later
    rescue => e
      Rails.logger.error("SyncInvestmentItemsJob: #{item.id}: #{e.class}: #{e.message}")
    end
  end
end
