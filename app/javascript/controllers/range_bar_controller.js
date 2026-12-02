import { Controller } from "@hotwired/stimulus";

// The dashboard's time range bar (UI::RangeBar). Marks a picked preset at once,
// before the dashboard re-renders, and shows or hides the custom From/To form.
export default class extends Controller {
  static targets = ["custom", "customButton", "label"];

  pick(event) {
    this.#activate(event.currentTarget);
    this.customTarget.classList.add("hidden");
  }

  toggleCustom() {
    const opening = this.customTarget.classList.toggle("hidden") === false;
    this.customButtonTarget.setAttribute("aria-expanded", String(opening));
    if (opening) this.customTarget.querySelector("input[type=date]")?.focus();
  }

  submit() {
    const [from, to] = this.customTarget.querySelectorAll("input[type=date]");
    // A range picked back to front is still the range the person meant.
    if (from.value && to.value && from.value > to.value) {
      [from.value, to.value] = [to.value, from.value];
    }
    this.#activate(this.customButtonTarget);
  }

  #activate(segment) {
    for (const el of this.element.querySelectorAll(
      ".segmented-control__segment",
    )) {
      el.classList.toggle("segmented-control__segment--active", el === segment);
    }
  }
}
