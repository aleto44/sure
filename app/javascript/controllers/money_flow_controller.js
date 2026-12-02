import { Controller } from "@hotwired/stimulus";

// The dashboard's Money In / Out widget: picking a month on its chart loads
// that month's totals into the summary frame below; clearing the pick (or
// picking the same month again) goes back to the whole range.
export default class extends Controller {
  static targets = ["chart"];
  static values = { url: String, rangeStart: String, rangeEnd: String };

  select({ detail }) {
    if (!detail) {
      this.clear();
      return;
    }
    this.#setSelected(detail.startDate);
    this.#load(detail.startDate, detail.endDate, true);
  }

  clear() {
    this.#setSelected("");
    this.#load(this.rangeStartValue, this.rangeEndValue, false);
  }

  #setSelected(startDate) {
    if (this.hasChartTarget)
      this.chartTarget.dataset.barChartSelectedValue = startDate;
  }

  #load(startDate, endDate, month) {
    const frame = this.element.querySelector("turbo-frame#money_flow_summary");
    if (!frame) return;

    const url = new URL(this.urlValue, window.location.origin);
    url.searchParams.set("start_date", startDate);
    url.searchParams.set("end_date", endDate);
    if (month) url.searchParams.set("month", "1");
    frame.src = url.toString();
  }
}
