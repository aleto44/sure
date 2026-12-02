class UI::RangeBar < ApplicationComponent
  # The dashboard's time range: the common ranges as one row of segments, plus
  # "Custom" for any From/To dates. Every widget that follows the dashboard's
  # range reads the same `start_date`/`end_date` or `period` params this sets.
  #
  # The presets are links that re-render `frame`; the custom range is a GET form
  # to the same place. On a phone the row scrolls sideways instead of wrapping.
  PRESETS = %w[current_month last_month last_30_days last_90_days current_year last_365_days last_5_years all_time].freeze

  attr_reader :selected, :url, :frame, :extra_params

  def initialize(selected:, url:, frame: nil, extra_params: {})
    @selected = selected
    @url = url
    @frame = frame
    @extra_params = (extra_params || {}).to_h.symbolize_keys
  end

  def presets
    PRESETS.map { |key| [ key, t("UI.range_bar.presets.#{key}") ] }
  end

  def selected?(key)
    selected.key == key
  end

  # A range the bar has no segment for: picked dates, or an older saved
  # default such as 7D. Its dates show in the custom form.
  def custom?
    !PRESETS.include?(selected.key)
  end

  def href_for(key)
    "#{url}?#{extra_params.merge(period: key).to_query}"
  end

  def range_label
    I18n.t("UI.range_bar.range",
           start_date: I18n.l(selected.start_date, format: :long),
           end_date: I18n.l(selected.end_date, format: :long))
  end

  # Flattened for hidden form fields: arrays become repeated `name[]` fields.
  def hidden_fields
    extra_params.except(:period, :start_date, :end_date).flat_map do |name, value|
      Array(value).map { |v| [ value.is_a?(Array) ? "#{name}[]" : name.to_s, v ] }
    end
  end
end
