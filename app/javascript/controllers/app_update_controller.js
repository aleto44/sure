import { Controller } from "@hotwired/stimulus";

// Reveals the update card once the server runs a newer deploy than the one
// this page was rendered by. Checks when the app comes back to the
// foreground, when the network returns, and every 10 minutes while visible.
export default class extends Controller {
  static values = {
    url: String,
    current: String,
    interval: { type: Number, default: 10 * 60 * 1000 },
  };

  connect() {
    this.checkIfVisible = this.checkIfVisible.bind(this);
    document.addEventListener("visibilitychange", this.checkIfVisible);
    window.addEventListener("online", this.checkIfVisible);
    this.timer = setInterval(this.checkIfVisible, this.intervalValue);
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.checkIfVisible);
    window.removeEventListener("online", this.checkIfVisible);
    clearInterval(this.timer);
  }

  checkIfVisible() {
    if (document.visibilityState === "visible") this.check();
  }

  async check() {
    try {
      const response = await fetch(this.urlValue, {
        cache: "no-store",
        headers: { Accept: "application/json" },
      });
      if (!response.ok) return;
      const { commit } = await response.json();
      if (commit && commit !== this.currentValue) this.element.hidden = false;
    } catch {
      // Offline or mid-deploy: the next check will tell.
    }
  }

  reload() {
    window.location.reload();
  }
}
