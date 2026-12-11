# Settings > Live stock prices: connect a Tiingo key so stock and ETF values
# fill in between Plaid updates (Family::LiveQuotable). Admins only, like Bank sync.
class Settings::LiveQuotesController < ApplicationController
  layout "settings"

  before_action :ensure_admin

  def show
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t("breadcrumbs.live_quotes"), nil ]
    ]
    @family = Current.family
    @securities_count = @family.live_quotes_enabled? ? @family.live_quotable_securities.count : 0
  end

  def update
    key = params.fetch(:live_quotes, {}).permit(:tiingo_key)[:tiingo_key].to_s.gsub(/[^A-Za-z0-9]/, "")

    if key.blank?
      redirect_to settings_live_quotes_path, alert: t(".blank")
    elsif Current.family.connect_live_quotes!(key)
      RefreshLiveQuotesJob.perform_later(Current.family.id)
      redirect_to settings_live_quotes_path, notice: t(".connected")
    else
      redirect_to settings_live_quotes_path, alert: t(".rejected")
    end
  end

  def refresh
    RefreshLiveQuotesJob.perform_later(Current.family.id) if Current.family.live_quotes_enabled?
    redirect_to settings_live_quotes_path, notice: t(".started")
  end

  def destroy
    Current.family.disconnect_live_quotes!
    redirect_to settings_live_quotes_path, notice: t(".disconnected")
  end

  private
    def ensure_admin
      redirect_to root_path, alert: t("settings.providers.not_authorized") unless Current.user.admin?
    end
end
