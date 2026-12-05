import { Controller } from "@hotwired/stimulus";
import * as d3 from "d3";
import {
  DEFAULTS,
  project,
  monteCarlo,
  earliestSteady,
  workingTaxes,
} from "utils/retirement_projection";

// The Retire page (this fork only). Reads the inputs, runs the projection in the browser, draws the chart and saves
// the settings to the family (debounced). Everything defaults to the family's own data (the baseline); anything the
// user typed wins, and clearing a field goes back to the default.
const LIVE_KEYS = [ "brokerage", "brokerage_basis", "roth", "roth_contributions", "traditional", "hsa", "k529_balance" ];
const BASELINE_KEYS = [ ...LIVE_KEYS, "take_home", "raise", "roth_ira", "backdoor", "hsa_current", "dividend_yield", "interest_yield" ];
const SAVE_DELAY = 600;
const RECALC_DELAY = 150;
const SEARCH_PATHS = 250;
const SAFE_ODDS = 0.9;

const COLORS = {
  target: "var(--color-yellow-600)",
  median: "var(--color-blue-500)",
  band: "var(--color-blue-500)",
  brokerage: "var(--color-blue-500)",
  roth: "var(--color-green-600)",
  traditional: "var(--color-violet-500)",
  hsa: "var(--color-yellow-600)",
  k529: "var(--color-pink-500)",
  grid: "var(--color-gray-200)",
  axis: "var(--color-gray-500)",
};

export default class extends Controller {
  static targets = [
    "field", "headline", "subline", "reading", "chart", "legend", "retireSlider", "retireLabel",
    "tile", "viewButton", "dollarsButton", "kids", "kidCount", "spending", "spendingTotal", "derived", "group",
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
    this.searchToken = null;
  }

  // Settings as the model sees them ------------------------------------------------------------------------------

  params() {
    const b = this.baselineValue;
    const p = { ...DEFAULTS };
    for (const key of BASELINE_KEYS) if (b[key] !== undefined && b[key] !== null) p[key] = b[key];
    p.spending_now = Object.fromEntries((b.spending?.categories || []).map((c) => [ c.name, c.amount ]));
    const saved = { ...this.settings };
    const spendingNow = saved.spending_now || {};
    delete saved.spending_now;
    Object.assign(p, saved);
    Object.assign(p.spending_now, spendingNow);
    p.year = b.year;
    p.allocation = b.allocation;
    p.roth_conversions = b.roth_conversions || [];
    p.payout_schedule = b.payouts || [];
    p.pay_years = b.pay_years || [];
    p.kids = (this.settings.kids || []).map(Number);
    if (this.settings.age !== undefined && this.settings.age_year) p.age = this.settings.age + (b.year - this.settings.age_year);
    if (this.settings.bonus === undefined) p.bonus = this.defaultBonus(p);
    // A home and a spouse: dated a few years out until set, rent from the spending data.
    const rent = b.spending?.rent;
    if (this.settings.house_rent === undefined) p.house_rent = rent?.amount ?? 0;
    p.house_rent_category = rent?.category;
    p.house_year ??= b.year + 3;
    p.marriage_year ??= b.year + 2;
    p.spouse_age ??= p.age;
    p.retire_age = Math.min(Math.max(p.retire_age, p.age + 1), p.end_age - 1);
    return p;
  }

  // The bonus default: each recent year's cash bonus plus the deferred part (taxed at the marginal rate), averaged.
  defaultBonus(p) {
    const years = this.baselineValue.bonus_years || [];
    if (!years.length) return 0;
    let bonus = years.reduce((s, y) => s + y.cash + y.deferred * 0.6, 0) / years.length;
    for (let i = 0; i < 2; i++) {
      const tax = p.payout_tax ?? workingTaxes(p, p.take_home + bonus, p.k401, p.hsa_current).pay * 100;
      bonus = years.reduce((s, y) => s + y.cash + y.deferred * (1 - tax / 100), 0) / years.length;
    }
    return Math.round(bonus);
  }

  fill() {
    const p = this.params();
    for (const field of this.fieldTargets) {
      const value = p[field.dataset.key];
      if (field.dataset.kind === "flag") field.checked = !!value;
      else field.value = value ?? "";
    }
    this.renderKids(p);
    this.renderSpending(p);
    this.showGroups(p);
    this.syncSlider(p);
    this.markButtons();
  }

  // Input ---------------------------------------------------------------------------------------------------------

  changed(event) {
    const field = event.target;
    const key = field.dataset.key;
    if (field.dataset.kind === "flag") this.settings[key] = field.checked;
    else if (field.dataset.kind === "text") this.settings[key] = field.value;
    else if (field.value === "") delete this.settings[key];
    else {
      const n = Number(field.value);
      if (!Number.isFinite(n)) return;
      this.settings[key] = n;
    }
    if (key === "age") this.settings.age_year = this.baselineValue.year;
    if (key === "age" || key === "end_age") this.syncSlider(this.params());
    if (field.dataset.kind === "flag") this.showGroups(this.params());
    this.scheduleRecalc();
    this.scheduleSave();
  }

  spendingChanged(event) {
    const { category, part } = event.target.dataset;
    const store = part === "now" ? "spending_now" : "spending_retire";
    const map = { ...(this.settings[store] || {}) };
    if (event.target.value === "") delete map[category];
    else {
      const n = Number(event.target.value);
      if (!Number.isFinite(n)) return;
      map[category] = n;
    }
    this.settings[store] = map;
    this.updateSpendingTotal(this.params());
    this.scheduleRecalc();
    this.scheduleSave();
  }

  resetSpending() {
    delete this.settings.spending_now;
    delete this.settings.spending_retire;
    this.renderSpending(this.params());
    this.recalc();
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
    const { age, age_year: ageYear } = this.settings;
    this.settings = age === undefined ? {} : { age, age_year: ageYear };
    this.view = "steady";
    this.dollars = "today";
    this.fill();
    this.recalc();
    this.scheduleSave();
  }

  // Inputs built here ---------------------------------------------------------------------------------------------

  inputClass() {
    return this.fieldTargets.find((f) => f.type === "number")?.className || "";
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
      const input = this.numberInput(year, "input->retirement#kidChanged");
      input.dataset.index = index;
      wrapper.append(span, input);
      return wrapper;
    }));
  }

  numberInput(value, action) {
    const input = document.createElement("input");
    input.type = "number";
    input.inputMode = "decimal";
    input.step = "any";
    input.value = value ?? "";
    input.dataset.action = action;
    input.className = this.inputClass();
    return input;
  }

  // One row per category: spending now (a year) and the share kept in retirement.
  renderSpending(p) {
    const names = Object.keys(p.spending_now);
    const header = document.createElement("div");
    header.className = "grid grid-cols-[1fr_7rem_5rem] gap-2 text-xs text-secondary";
    for (const key of [ "spending.category", "spending.now", "spending.retire" ]) {
      const cell = document.createElement("span");
      cell.textContent = this.label(key);
      header.append(cell);
    }
    const rows = names.map((name) => {
      const row = document.createElement("div");
      row.className = "grid grid-cols-[1fr_7rem_5rem] gap-2 items-center";
      const label = document.createElement("span");
      label.className = "text-sm text-primary truncate";
      label.textContent = name;
      const now = this.numberInput(Math.round(p.spending_now[name]), "input->retirement#spendingChanged");
      Object.assign(now.dataset, { category: name, part: "now" });
      now.classList.add("privacy-sensitive");
      const retire = this.numberInput(p.spending_retire?.[name] ?? 100, "input->retirement#spendingChanged");
      Object.assign(retire.dataset, { category: name, part: "retire" });
      row.append(label, now, retire);
      return row;
    });
    this.spendingTarget.replaceChildren(header, ...rows);
    this.updateSpendingTotal(p);
  }

  updateSpendingTotal(p) {
    const now = Object.values(p.spending_now).reduce((s, v) => s + (Number(v) || 0), 0);
    const retired = Object.entries(p.spending_now).reduce((s, [ k, v ]) => s + (Number(v) || 0) * ((p.spending_retire?.[k] ?? 100) / 100), 0);
    this.spendingTotalTarget.textContent = this.label("spending.total", { now: this.money(now), retired: this.money(retired) });
  }

  syncSlider(p) {
    const slider = this.retireSliderTarget;
    slider.min = p.age + 1;
    slider.max = p.end_age - 1;
    slider.value = p.retire_age;
    this.retireLabelTarget.textContent = this.label("retire_at", { age: p.retire_age });
  }

  showGroups(p) {
    for (const el of this.groupTargets) el.hidden = !p[el.dataset.group];
  }

  markButtons() {
    for (const button of this.viewButtonTargets) this.mark(button, button.dataset.view === this.view);
    for (const button of this.dollarsButtonTargets) this.mark(button, button.dataset.dollars === this.dollars);
  }

  mark(button, active) {
    button.classList.toggle("segmented-control__segment--active", active);
    button.setAttribute("aria-pressed", String(active));
  }

  // Saving and recalculating ---------------------------------------------------------------------------------------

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
    this.renderDerived();
    // The searches don't depend on the chosen retirement age and take a moment: rerun them only when something else
    // changed, a step at a time so the page stays responsive.
    const { retire_age: _ignored, ...rest } = p;
    const signature = JSON.stringify(rest);
    if (signature === this.searchSignature) return;
    this.searchSignature = signature;
    this.earliest = null;
    this.renderTiles();
    this.search(p);
  }

  async search(p) {
    const token = {};
    this.searchToken = token;
    const stale = () => this.searchToken !== token;
    const pause = () => new Promise((resolve) => setTimeout(resolve, 0));
    await pause();
    if (stale()) return;
    const steady = earliestSteady(p);
    let low = p.age + 1;
    let high = p.end_age - 1;
    let safe = null;
    await pause();
    if (stale()) return;
    if (monteCarlo(p, high, SEARCH_PATHS, false).success >= SAFE_ODDS) {
      while (low < high) {
        await pause();
        if (stale()) return;
        const mid = Math.floor((low + high) / 2);
        if (monteCarlo(p, mid, SEARCH_PATHS, false).success >= SAFE_ODDS) high = mid;
        else low = mid + 1;
      }
      safe = low;
    }
    if (stale()) return;
    this.earliest = { steady, safe };
    this.renderTiles();
  }

  // Display -------------------------------------------------------------------------------------------------------

  // Today's dollars, or inflated to the year they'd be spent.
  adjust(value, age) {
    if (this.dollars !== "future") return value;
    return value * Math.pow(1 + this.p.inflation / 100, age - this.p.age);
  }

  money(value) {
    const abs = Math.abs(value);
    let text;
    if (abs >= 1e6) text = `${(abs / 1e6).toFixed(abs >= 1e7 ? 1 : 2)}M`;
    else if (abs >= 1e3) text = `${(abs / 1e3).toFixed(0)}k`;
    else text = abs.toFixed(0);
    const symbol = new Intl.NumberFormat(undefined, { style: "currency", currency: this.currencyValue || "USD", maximumFractionDigits: 0 })
      .formatToParts(0).find((part) => part.type === "currency")?.value || "$";
    return `${value < 0 ? "-" : ""}${symbol}${text}`;
  }

  exactMoney(value) {
    return new Intl.NumberFormat(undefined, { style: "currency", currency: this.currencyValue || "USD", maximumFractionDigits: 0 }).format(value);
  }

  percent(rate, digits = 0) {
    return `${(rate * 100).toFixed(digits)}%`;
  }

  label(key, values = {}) {
    let text = this.labelsValue[key] || key;
    for (const [ name, value ] of Object.entries(values)) text = text.replaceAll(`{${name}}`, value);
    return text;
  }

  // Figures the model works out from the inputs, shown where they're used.
  renderDerived() {
    const run = this.steady;
    const w = run.working;
    const values = {
      gross: this.label("derived.gross", { amount: this.money(w.gross), bracket: this.percent(w.federal), ordinary: this.percent(w.ordinary, 1), qualified: this.percent(w.qualified, 1) }),
      payout_tax: this.label("derived.payout_tax", { percent: this.percent(run.payoutTax / 100, 1) }),
      match: this.label("derived.match", { amount: this.money(run.match), salary: this.money(run.salary) }),
      ss: this.label("derived.ss", {
        amount: this.money(run.ssEstimate), age: this.p.ss_age, retire: this.p.retire_age,
        years: run.ssRecord.filter((r) => r.earnings > 0).length,
        cut: this.money(run.ssYearly * 0.77),
      }),
      health: this.label("derived.health", { amount: this.money(run.firstHealth) }),
      house: this.houseText(run.home),
      spouse: run.spouse
        ? this.label("derived.spouse", { year: run.spouse.marriage, amount: this.money(run.spouse.ss), until: run.spouse.ssYear, stop: run.spouse.stop })
        : this.label("derived.spouse_none"),
    };
    for (const el of this.derivedTargets) el.textContent = values[el.dataset.derived] || "";
    const ss = this.fieldTargets.find((f) => f.dataset.key === "ss_amount");
    if (ss) ss.placeholder = Math.round(run.ssEstimate);
    const payoutTax = this.fieldTargets.find((f) => f.dataset.key === "payout_tax");
    if (payoutTax) payoutTax.placeholder = run.payoutTax.toFixed(1);
    const down = this.fieldTargets.find((f) => f.dataset.key === "house_down");
    if (down) down.placeholder = Math.round(this.p.house_price * 0.2);
    const spouseStop = this.fieldTargets.find((f) => f.dataset.key === "spouse_retire_year");
    if (spouseStop) spouseStop.placeholder = this.p.year + (this.p.retire_age - this.p.age);
    const bonus = this.fieldTargets.find((f) => f.dataset.key === "bonus");
    if (bonus && this.settings.bonus === undefined && document.activeElement !== bonus) bonus.value = this.p.bonus;
  }

  houseText(home) {
    if (!home) return "";
    const first = home.years[0] || { payment: 0, pmi: 0 };
    const text = this.label("derived.house", {
      loan: this.exactMoney(home.loan),
      monthly: this.exactMoney(home.monthly),
      first: this.exactMoney(first.payment + first.pmi + home.upkeep),
      rent: this.exactMoney(home.rent),
      payoff: home.payoffYear,
      age: this.p.age + (home.payoffYear - this.p.year),
      upkeep: this.exactMoney(home.upkeep),
      upfront: this.exactMoney(home.down + home.closing),
    });
    return first.pmi > 0 ? `${text} ${this.label("derived.house_pmi", { amount: this.exactMoney(first.pmi) })}` : text;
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
      spending: this.money(run.spendRetired),
      health: this.money(run.firstHealth),
      penalties: this.money(run.penalties),
      tax_rate: this.percent(run.taxRate, 1),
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
      const keys = [ "traditional", "roth", "brokerage", "hsa", "k529" ];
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
      const top = y.domain()[1];
      const band = (lo, hi) => d3.area().x((d) => x(d.age)).y0((d) => y(Math.min(d[lo], top))).y1((d) => y(Math.min(d[hi], top))).curve(d3.curveMonotoneX);
      svg.append("path").datum(data.bands).attr("d", band("p10", "p90")).attr("fill", COLORS.band).attr("fill-opacity", 0.12);
      svg.append("path").datum(data.bands).attr("d", band("p25", "p75")).attr("fill", COLORS.band).attr("fill-opacity", 0.22);
      svg.append("path").datum(data.bands)
        .attr("d", d3.line().x((d) => x(d.age)).y((d) => y(Math.min(d.p50, top))).curve(d3.curveMonotoneX))
        .attr("fill", "none").attr("stroke", COLORS.median).attr("stroke-width", 2);
      legend.push([ COLORS.median, this.label("legend.median") ], [ COLORS.band, this.label("legend.band_inner"), 0.3 ], [ COLORS.band, this.label("legend.band_outer"), 0.12 ]);
    } else {
      svg.append("path").datum(data.line)
        .attr("d", d3.line().x((d) => x(d.age)).y((d) => y(d.value)).curve(d3.curveMonotoneX))
        .attr("fill", "none").attr("stroke", "currentColor").attr("class", "text-primary").attr("stroke-width", 2);
      legend.push([ "currentColor", this.label("legend.total") ]);
    }

    if (data.target?.length) {
      const top = y.domain()[1];
      svg.append("path").datum(data.target.map((d) => ({ ...d, value: Math.min(d.value, top) })))
        .attr("d", d3.line().x((d) => x(d.age)).y((d) => y(d.value)).curve(d3.curveStepAfter))
        .attr("fill", "none").attr("stroke", COLORS.target).attr("stroke-width", 1.5).attr("stroke-dasharray", "4,3");
      legend.push([ COLORS.target, this.label("legend.target") ]);
    }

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
