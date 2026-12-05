import { Controller } from "@hotwired/stimulus";
import * as d3 from "d3";
import {
  DEFAULTS,
  project,
  monteCarlo,
  earliestSteady,
  earliestSafe,
} from "utils/retirement_projection";

// The Retire page (this fork only). Reads the inputs, runs the projection in the browser, draws the chart and saves
// the settings to the family (debounced). Balances, take-home pay and spending default to the family's live figures
// (the baseline); anything the user typed wins.
const LIVE_KEYS = [ "brokerage", "brokerage_basis", "roth", "roth_contributions", "traditional", "hsa" ];
const BASELINE_KEYS = [ ...LIVE_KEYS, "take_home", "bonus", "raise", "roth_ira", "expenses" ];
const SAVE_DELAY = 600;
const RECALC_DELAY = 120;

const COLORS = {
  target: "var(--color-yellow-600)",
  median: "var(--color-blue-500)",
  band: "var(--color-blue-500)",
  brokerage: "var(--color-blue-500)",
  roth: "var(--color-green-600)",
  traditional: "var(--color-violet-500)",
  hsa: "var(--color-yellow-600)",
  grid: "var(--color-gray-200)",
  axis: "var(--color-gray-500)",
};

export default class extends Controller {
  static targets = [
    "field", "headline", "subline", "reading", "chart", "legend", "retireSlider", "retireLabel",
    "tile", "viewButton", "dollarsButton", "kids", "kidCount",
  ];
  static values = { baseline: Object, plan: Object, labels: Object, url: String, currency: String };

  connect() {
    this.settings = { ...this.planValue };
    this.view = this.settings.view || "steady";
    this.dollars = this.settings.dollars || "today";
    this.fill();
    this.recalc();
    this.observer = new ResizeObserver(() => this.draw());
    this.observer.observe(this.chartTarget);
  }

  disconnect() {
    this.observer?.disconnect();
    clearTimeout(this.saveTimer);
    clearTimeout(this.recalcTimer);
    clearTimeout(this.searchTimer);
  }

  // Settings as the model sees them: saved values over live ones over defaults.
  params() {
    const b = this.baselineValue;
    const p = { ...DEFAULTS };
    for (const key of BASELINE_KEYS) if (b[key] !== undefined) p[key] = b[key];
    Object.assign(p, this.settings);
    p.year = b.year;
    p.roth_conversions = b.roth_conversions || [];
    p.payout_schedule = b.payouts || [];
    p.kids = (this.settings.kids || []).map(Number);
    // An age typed in an earlier year moves on by itself.
    if (this.settings.age !== undefined && this.settings.age_year) p.age = this.settings.age + (b.year - this.settings.age_year);
    p.retire_age = Math.min(Math.max(p.retire_age, p.age + 1), p.end_age - 1);
    return p;
  }

  fill() {
    const p = this.params();
    for (const field of this.fieldTargets) {
      const value = p[field.dataset.key];
      if (field.dataset.kind === "flag") field.checked = !!value;
      else field.value = value ?? "";
    }
    this.renderKids(p);
    this.syncSlider(p);
    this.markButtons();
  }

  changed(event) {
    const field = event.target;
    const key = field.dataset.key;
    if (field.dataset.kind === "flag") this.settings[key] = field.checked;
    else if (field.dataset.kind === "text") this.settings[key] = field.value;
    else {
      if (field.value === "") return;
      const n = Number(field.value);
      if (!Number.isFinite(n)) return;
      this.settings[key] = n;
    }
    if (key === "age") this.settings.age_year = this.baselineValue.year;
    if (key === "age" || key === "end_age") this.syncSlider(this.params());
    this.scheduleRecalc();
    this.scheduleSave();
  }

  retireAgeChanged(event) {
    this.settings.retire_age = Number(event.target.value);
    this.syncSlider(this.params());
    this.scheduleRecalc();
    this.scheduleSave();
  }

  setView({ params: { view } }) {
    this.view = view;
    this.settings.view = view;
    this.markButtons();
    this.render();
    this.scheduleSave();
  }

  setDollars({ params: { dollars } }) {
    this.dollars = dollars;
    this.settings.dollars = dollars;
    this.markButtons();
    this.render();
    this.scheduleSave();
  }

  addKid() {
    const kids = [ ...(this.settings.kids || []) ];
    if (kids.length >= 10) return;
    const last = kids.length ? kids[kids.length - 1] : this.baselineValue.year;
    kids.push(Number(last) + 2);
    this.settings.kids = kids;
    this.renderKids(this.params());
    this.scheduleRecalc();
    this.scheduleSave();
  }

  removeKid() {
    const kids = [ ...(this.settings.kids || []) ];
    kids.pop();
    this.settings.kids = kids;
    this.renderKids(this.params());
    this.scheduleRecalc();
    this.scheduleSave();
  }

  kidChanged(event) {
    const index = Number(event.target.dataset.index);
    const year = Number(event.target.value);
    if (!Number.isFinite(year) || year < 1900) return;
    const kids = [ ...(this.settings.kids || []) ];
    kids[index] = year;
    this.settings.kids = kids;
    this.scheduleRecalc();
    this.scheduleSave();
  }

  useLiveBalances() {
    for (const key of LIVE_KEYS) delete this.settings[key];
    this.fill();
    this.recalc();
    this.scheduleSave();
  }

  reset(event) {
    if (!window.confirm(event.currentTarget.dataset.confirmText)) return;
    this.settings = {};
    this.view = "steady";
    this.dollars = "today";
    this.fill();
    this.recalc();
    this.scheduleSave();
  }

  renderKids(p) {
    this.kidCountTarget.textContent = p.kids.length;
    const label = this.labelsValue["fields.kid_year"];
    this.kidsTarget.replaceChildren(...p.kids.map((year, index) => {
      const wrapper = document.createElement("label");
      wrapper.className = "block space-y-1";
      const span = document.createElement("span");
      span.className = "text-sm text-secondary";
      span.textContent = label.replace("{number}", index + 1);
      const input = document.createElement("input");
      input.type = "number";
      input.inputMode = "numeric";
      input.step = "1";
      input.value = year;
      input.dataset.index = index;
      input.dataset.action = "input->retirement#kidChanged";
      input.className = this.fieldTargets.find((f) => f.type === "number")?.className || "";
      wrapper.append(span, input);
      return wrapper;
    }));
  }

  syncSlider(p) {
    const slider = this.retireSliderTarget;
    slider.min = p.age + 1;
    slider.max = p.end_age - 1;
    slider.value = p.retire_age;
    this.retireLabelTarget.textContent = this.label("retire_at", { age: p.retire_age });
  }

  markButtons() {
    for (const button of this.viewButtonTargets) this.mark(button, button.dataset.view === this.view);
    for (const button of this.dollarsButtonTargets) this.mark(button, button.dataset.dollars === this.dollars);
  }

  mark(button, active) {
    button.classList.toggle("segmented-control__segment--active", active);
    button.setAttribute("aria-pressed", String(active));
  }

  scheduleRecalc() {
    clearTimeout(this.recalcTimer);
    this.recalcTimer = setTimeout(() => this.recalc(), RECALC_DELAY);
  }

  scheduleSave() {
    clearTimeout(this.saveTimer);
    this.saveTimer = setTimeout(() => this.save(), SAVE_DELAY);
  }

  async save() {
    const token = document.querySelector("meta[name='csrf-token']")?.content;
    try {
      await fetch(this.urlValue, {
        method: "PATCH",
        headers: { "Content-Type": "application/json", "X-CSRF-Token": token, Accept: "application/json" },
        body: JSON.stringify({ plan: this.settings }),
      });
    } catch (_error) {
      // Offline: the next change saves everything again.
    }
  }

  recalc() {
    const p = this.params();
    this.p = p;
    this.steady = project(p);
    this.mc = monteCarlo(p);
    this.render();
    // The searches don't depend on the chosen retirement age and take a moment: rerun them only when something
    // else changed, after the chart has painted.
    const { retire_age: _ignored, ...rest } = p;
    const signature = JSON.stringify(rest);
    if (signature === this.searchSignature) return;
    this.searchSignature = signature;
    this.earliest = null;
    this.renderTiles();
    clearTimeout(this.searchTimer);
    this.searchTimer = setTimeout(() => {
      this.earliest = { steady: earliestSteady(p), safe: earliestSafe(p) };
      this.renderTiles();
    }, 0);
  }

  // Today's dollars, or inflated to the year they'd be spent.
  adjust(value, age) {
    if (this.dollars !== "future") return value;
    return value * Math.pow(1 + this.p.inflation / 100, age - this.p.age);
  }

  money(value) {
    const abs = Math.abs(value);
    const format = (n, suffix, digits) => `${n.toFixed(digits)}${suffix}`;
    let text;
    if (abs >= 1e6) text = format(abs / 1e6, "M", abs >= 1e7 ? 1 : 2);
    else if (abs >= 1e3) text = format(abs / 1e3, "k", 0);
    else text = format(abs, "", 0);
    const symbol = new Intl.NumberFormat(undefined, { style: "currency", currency: this.currencyValue || "USD", maximumFractionDigits: 0 })
      .formatToParts(0).find((part) => part.type === "currency")?.value || "$";
    return `${value < 0 ? "-" : ""}${symbol}${text}`;
  }

  label(key, values = {}) {
    let text = this.labelsValue[key] || key;
    for (const [ name, value ] of Object.entries(values)) text = text.replaceAll(`{${name}}`, value);
    return text;
  }

  render() {
    if (!this.p) return;
    const p = this.p;
    const run = this.steady;
    const retireIndex = p.retire_age - p.age;
    if (this.view === "monte_carlo") {
      const median = this.mc.bands[retireIndex]?.p50 ?? 0;
      this.headlineTarget.textContent = this.label("headline.success", { percent: Math.round(this.mc.success * 100), age: p.end_age });
      this.sublineTarget.textContent = this.label("headline.median", { amount: this.money(this.adjust(median, p.retire_age)) });
    } else {
      this.headlineTarget.textContent = `${this.money(this.adjust(run.atRetirement ?? 0, p.retire_age))} ${this.label("headline.at_retirement", { age: p.retire_age })}`;
      this.sublineTarget.textContent = run.depletedAge === null
        ? this.label("headline.lasts", { age: p.end_age })
        : this.label("headline.runs_out", { age: run.depletedAge });
    }
    this.readingTarget.textContent = "";
    this.renderTiles();
    this.draw();
  }

  renderTiles() {
    if (!this.p) return;
    const p = this.p;
    const run = this.steady;
    const never = this.label("tiles.never", { age: p.end_age });
    const values = {
      fi_age: run.fiAge ?? never,
      earliest_steady: this.earliest ? (this.earliest.steady ?? never) : "…",
      earliest_safe: this.earliest ? (this.earliest.safe ?? never) : "…",
      success: `${Math.round(this.mc.success * 100)}%`,
      saving: this.money(run.savingThisYear),
      penalties: this.money(run.penalties),
      tax_rate: `${(run.taxRate * 100).toFixed(1)}%`,
    };
    for (const tile of this.tileTargets) tile.textContent = values[tile.dataset.tile];
    const hint = this.element.querySelector("[data-tile-hint='success']");
    if (hint) hint.textContent = this.label("tiles.success_hint", { age: p.end_age });
  }

  // Chart ----------------------------------------------------------------------------------------------------------

  series() {
    const p = this.p;
    const run = this.steady;
    const ages = run.ages;
    if (this.view === "accounts") {
      const keys = [ "traditional", "roth", "brokerage", "hsa" ];
      const rows = ages.map((age, i) => {
        const row = { age };
        for (const key of keys) row[key] = Math.max(0, this.adjust(run.accounts[i][key], age));
        return row;
      });
      return { kind: "stack", keys, rows };
    }
    const target = ages.map((age, i) => ({ age, value: this.adjust(run.targets[i], age) })).filter((d) => d.age < p.retire_age + 1);
    if (this.view === "monte_carlo") {
      const bands = this.mc.bands.map((b, i) => {
        const age = ages[i];
        const a = (v) => this.adjust(v, age);
        return { age, p10: a(b.p10), p25: a(b.p25), p50: a(b.p50), p75: a(b.p75), p90: a(b.p90) };
      });
      return { kind: "bands", bands, target };
    }
    return { kind: "line", line: ages.map((age, i) => ({ age, value: this.adjust(run.totals[i], age) })), target };
  }

  draw() {
    if (!this.p) return;
    const el = this.chartTarget;
    const width = el.clientWidth;
    const height = el.clientHeight;
    if (!width || !height) return;
    const margin = { top: 8, right: 8, bottom: 22, left: 44 };
    const data = this.series();
    const p = this.p;

    const yMax = (() => {
      if (data.kind === "stack") return d3.max(data.rows, (r) => data.keys.reduce((s, k) => s + r[k], 0));
      if (data.kind === "bands") return d3.max(data.bands, (b) => b.p75) * 1.15;
      return d3.max(data.line, (d) => d.value);
    })() || 1;
    const targetMax = d3.max(data.target || [], (d) => d.value) || 0;

    const x = d3.scaleLinear().domain([ p.age, p.end_age ]).range([ margin.left, width - margin.right ]);
    const y = d3.scaleLinear().domain([ 0, Math.max(yMax, Math.min(targetMax, yMax * 1.5)) ]).nice().range([ height - margin.bottom, margin.top ]);

    const svg = d3.create("svg").attr("width", width).attr("height", height).attr("class", "overflow-visible select-none");

    svg.append("g")
      .attr("transform", `translate(0,${height - margin.bottom})`)
      .call(d3.axisBottom(x).ticks(Math.min(8, Math.floor(width / 60))).tickFormat(d3.format("d")).tickSizeOuter(0))
      .call((g) => g.selectAll("text").attr("fill", COLORS.axis))
      .call((g) => g.selectAll("line,path").attr("stroke", COLORS.grid));
    svg.append("g")
      .attr("transform", `translate(${margin.left},0)`)
      .call(d3.axisLeft(y).ticks(4).tickFormat((v) => this.money(v)).tickSize(-(width - margin.left - margin.right)))
      .call((g) => g.select(".domain").remove())
      .call((g) => g.selectAll("text").attr("fill", COLORS.axis).attr("class", "privacy-sensitive"))
      .call((g) => g.selectAll("line").attr("stroke", COLORS.grid).attr("stroke-dasharray", "2,3"));

    const legend = [];
    if (data.kind === "stack") {
      const stack = d3.stack().keys(data.keys)(data.rows);
      const area = d3.area().x((d) => x(d.data.age)).y0((d) => y(d[0])).y1((d) => y(d[1])).curve(d3.curveMonotoneX);
      svg.append("g").selectAll("path").data(stack).join("path")
        .attr("d", area).attr("fill", (s) => COLORS[s.key]).attr("fill-opacity", 0.75);
      for (const key of [ ...data.keys ].reverse()) legend.push([ COLORS[key], this.label(`legend.${key}`) ]);
    } else if (data.kind === "bands") {
      const band = (lo, hi) => d3.area().x((d) => x(d.age)).y0((d) => y(Math.min(d[lo], y.domain()[1]))).y1((d) => y(Math.min(d[hi], y.domain()[1]))).curve(d3.curveMonotoneX);
      svg.append("path").datum(data.bands).attr("d", band("p10", "p90")).attr("fill", COLORS.band).attr("fill-opacity", 0.12);
      svg.append("path").datum(data.bands).attr("d", band("p25", "p75")).attr("fill", COLORS.band).attr("fill-opacity", 0.22);
      svg.append("path").datum(data.bands)
        .attr("d", d3.line().x((d) => x(d.age)).y((d) => y(Math.min(d.p50, y.domain()[1]))).curve(d3.curveMonotoneX))
        .attr("fill", "none").attr("stroke", COLORS.median).attr("stroke-width", 2);
      legend.push([ COLORS.median, this.label("legend.median") ], [ COLORS.band, this.label("legend.band_inner"), 0.3 ], [ COLORS.band, this.label("legend.band_outer"), 0.12 ]);
    } else {
      svg.append("path").datum(data.line)
        .attr("d", d3.line().x((d) => x(d.age)).y((d) => y(d.value)).curve(d3.curveMonotoneX))
        .attr("fill", "none").attr("stroke", "currentColor").attr("class", "text-primary").attr("stroke-width", 2);
      legend.push([ "currentColor", this.label("legend.total") ]);
    }

    if (data.target?.length) {
      svg.append("path").datum(data.target.map((d) => ({ ...d, value: Math.min(d.value, y.domain()[1]) })))
        .attr("d", d3.line().x((d) => x(d.age)).y((d) => y(d.value)).curve(d3.curveStepAfter))
        .attr("fill", "none").attr("stroke", COLORS.target).attr("stroke-width", 1.5).attr("stroke-dasharray", "4,3");
      legend.push([ COLORS.target, this.label("legend.target") ]);
    }

    // Retirement marker
    svg.append("line")
      .attr("x1", x(p.retire_age)).attr("x2", x(p.retire_age))
      .attr("y1", margin.top).attr("y2", height - margin.bottom)
      .attr("stroke", COLORS.axis).attr("stroke-dasharray", "3,3");

    // Tap or slide to read a value; it stays until the next tap.
    const guide = svg.append("line").attr("y1", margin.top).attr("y2", height - margin.bottom)
      .attr("stroke", COLORS.axis).attr("visibility", "hidden");
    const read = (event) => {
      const [ px ] = d3.pointer(event);
      const age = Math.round(Math.min(p.end_age, Math.max(p.age, x.invert(px))));
      guide.attr("x1", x(age)).attr("x2", x(age)).attr("visibility", "visible");
      this.readingTarget.textContent = this.readingFor(data, age);
    };
    svg.append("rect")
      .attr("x", margin.left).attr("y", 0).attr("width", width - margin.left - margin.right).attr("height", height)
      .attr("fill", "transparent").style("touch-action", "pan-y")
      .on("pointerdown pointermove", read);

    el.replaceChildren(svg.node());
    this.legendTarget.replaceChildren(...legend.map(([ color, text, opacity ]) => {
      const item = document.createElement("span");
      item.className = "inline-flex items-center gap-1.5";
      const swatch = document.createElement("span");
      swatch.className = "inline-block w-3 h-3 rounded-sm";
      if (color === "currentColor") swatch.classList.add("bg-inverse");
      else swatch.style.background = color;
      if (opacity) swatch.style.opacity = opacity;
      item.append(swatch, document.createTextNode(text));
      return item;
    }));
  }

  readingFor(data, age) {
    const amount = (() => {
      if (data.kind === "stack") {
        const row = data.rows.find((r) => r.age === age);
        if (!row) return "";
        const total = data.keys.reduce((s, k) => s + row[k], 0);
        const parts = data.keys.filter((k) => row[k] > 0.5).map((k) => `${this.label(`legend.${k}`)} ${this.money(row[k])}`);
        return `${this.money(total)} (${parts.join(", ")})`;
      }
      if (data.kind === "bands") {
        const b = data.bands.find((r) => r.age === age);
        return b ? `${this.money(b.p50)} (${this.money(b.p10)} - ${this.money(b.p90)})` : "";
      }
      const d = data.line.find((r) => r.age === age);
      return d ? this.money(d.value) : "";
    })();
    return this.label("headline.reading", { age, amount });
  }
}
