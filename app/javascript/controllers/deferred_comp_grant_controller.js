import { Controller } from "@hotwired/stimulus";

// The grant form: shows the options-only fields for options, and fills the
// vesting schedule with equal yearly installments from total, count and the
// first vesting date. Rows can still be edited, added and removed by hand.
export default class extends Controller {
  static targets = [
    "optionsOnly",
    "hint",
    "hintText",
    "total",
    "count",
    "firstOn",
    "rows",
    "row",
    "template",
    "destroy",
    "rowDate",
    "rowQuantity",
    "grantedOn",
    "expiresOn",
  ];
  static values = { kind: String, termYears: Number };

  connect() {
    this.expiryEditedByHand =
      this.hasExpiresOnTarget && this.expiresOnTarget.value !== "";
    this.refreshKind();
    if (this.liveRows().length === 0) this.addRow();
  }

  kindChanged(event) {
    this.kindValue = event.target.value;
    this.refreshKind();
    this.suggestExpiry();
  }

  // Options usually share one term: fill the expiry from the grant date,
  // until the expiry is typed in by hand.
  suggestExpiry() {
    if (this.kindValue !== "options" || !this.termYearsValue) return;
    if (!this.hasExpiresOnTarget || !this.hasGrantedOnTarget) return;
    if (this.expiryEditedByHand && this.expiresOnTarget.value) return;
    const granted = this.grantedOnTarget.value;
    if (!granted) return;
    const [y, m, d] = granted.split("-");
    this.expiresOnTarget.value = `${String(Number(y) + this.termYearsValue).padStart(4, "0")}-${m}-${d}`;
  }

  expiryEdited() {
    this.expiryEditedByHand = true;
  }

  refreshKind() {
    const options = this.kindValue === "options";
    for (const el of this.optionsOnlyTargets) el.hidden = !options;
    const hint = this.hintTextTargets.find(
      (t) => t.dataset.kind === this.kindValue,
    );
    this.hintTarget.textContent = hint ? hint.content.textContent : "";
  }

  fill() {
    const total = Number.parseFloat(this.totalTarget.value);
    const count = Math.min(
      Math.max(Number.parseInt(this.countTarget.value, 10) || 1, 1),
      20,
    );
    const first = this.firstOnTarget.value;
    if (!(total > 0) || !first) {
      (total > 0 ? this.firstOnTarget : this.totalTarget).focus();
      return;
    }

    for (const row of this.liveRows()) this.removeRowElement(row);

    // Four decimals, like the database; the last installment takes the rest.
    const each = Math.round((total / count) * 10000) / 10000;
    const [y, m, d] = first.split("-").map(Number);
    for (let i = 0; i < count; i++) {
      const qty =
        i === count - 1
          ? Math.round((total - each * (count - 1)) * 10000) / 10000
          : each;
      const date = `${String(y + i).padStart(4, "0")}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
      this.addRow(date, qty);
    }
  }

  addRow(date = "", quantity = "") {
    const html = this.templateTarget.innerHTML.replaceAll(
      "NEW_ROW",
      `${Date.now()}${Math.floor(Math.random() * 1000)}`,
    );
    this.rowsTarget.insertAdjacentHTML("beforeend", html);
    const row = this.rowsTarget.lastElementChild;
    if (typeof date === "string" && date) {
      row.querySelector("input[type=date]").value = date;
    }
    if (quantity !== "" && typeof quantity === "number") {
      row.querySelector("input[type=number]").value = String(quantity);
    }
  }

  removeRow(event) {
    this.removeRowElement(event.target.closest("[data-deferred-comp-grant-target~='row']"));
  }

  removeRowElement(row) {
    const id = row.querySelector("input[name$='[id]']");
    if (id) {
      // A saved row stays in the form, hidden, so the server deletes it.
      row.querySelector("input[name$='[_destroy]']").value = "1";
      row.hidden = true;
      for (const input of row.querySelectorAll("input[type=date], input[type=number]")) {
        input.required = false;
      }
    } else {
      row.remove();
    }
  }

  liveRows() {
    return this.rowTargets.filter((row) => !row.hidden);
  }
}
