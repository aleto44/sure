import { Controller } from "@hotwired/stimulus";

// Swaps the picker's chevron for a spinner once a period is picked, until the
// page or frame it reloads replaces the picker.
export default class extends Controller {
  static targets = ["chevron", "spinner"];

  pick(event) {
    if (!event.target.closest("a[href]")) return;
    this.chevronTarget.classList.add("hidden");
    this.spinnerTarget.classList.remove("hidden");
  }
}
