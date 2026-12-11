# Fetches live stock quotes for every family with a live-quote key (or one
# family, after it connects), every 5 minutes while the US market is open
# (config/schedule.yml). One request per family covers all its tickers, well
# inside Tiingo's free 50 requests an hour.
class RefreshLiveQuotesJob < ApplicationJob
  queue_as :scheduled
  sidekiq_options lock: :until_executed, on_conflict: :log

  def perform(family_id = nil)
    families = family_id ? Family.where(id: family_id) : Family.where.not(live_quotes_tiingo_key: nil)
    families.find_each do |family|
      family.refresh_live_quotes!
    rescue => e
      Rails.logger.error("RefreshLiveQuotesJob: #{family.id}: #{e.class}: #{e.message}")
    end
  end
end
