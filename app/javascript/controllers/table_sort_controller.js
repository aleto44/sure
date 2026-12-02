import { Controller } from "@hotwired/stimulus";

// Sorts a table's body rows by a column, client side. Each sortable header is
// a button with data-action="table-sort#sort" and data-table-sort-key-param;
// each row carries the value as data-sort-<key> (numbers sort numerically,
// blanks last). Clicking the sorted column again flips the direction.
export default class extends Controller {
  static targets = ["body", "header"];
  static values = { key: String, direction: { type: String, default: "desc" } };

  sort({ params: { key } }) {
    if (this.keyValue === key) {
      this.directionValue = this.directionValue === "desc" ? "asc" : "desc";
    } else {
      this.keyValue = key;
      this.directionValue = key === "name" ? "asc" : "desc";
    }
    this.#apply();
  }

  #apply() {
    const key = this.keyValue;
    const sign = this.directionValue === "asc" ? 1 : -1;
    const attr = `sort${key.charAt(0).toUpperCase()}${key.slice(1)}`;
    const value = (row) => {
      const raw = row.dataset[attr];
      if (raw === undefined || raw === "") return null;
      const number = Number(raw);
      return Number.isNaN(number) ? raw.toLowerCase() : number;
    };

    const rows = Array.from(this.bodyTarget.rows);
    rows.sort((a, b) => {
      const va = value(a);
      const vb = value(b);
      if (va === null && vb === null) return 0;
      if (va === null) return 1;
      if (vb === null) return -1;
      return va < vb ? -sign : va > vb ? sign : 0;
    });
    this.bodyTarget.append(...rows);

    for (const header of this.headerTargets) {
      const active = header.dataset.tableSortKeyParam === key;
      header
        .closest("th")
        .setAttribute(
          "aria-sort",
          active ? (sign > 0 ? "ascending" : "descending") : "none",
        );
      header
        .querySelector("[data-sort-indicator]")
        ?.classList.toggle("invisible", !active);
      header
        .querySelector("[data-sort-indicator]")
        ?.classList.toggle("rotate-180", active && sign > 0);
    }
  }
}
