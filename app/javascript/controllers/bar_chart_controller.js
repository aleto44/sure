import { Controller } from "@hotwired/stimulus";
import * as d3 from "d3";
import { CHART_TOOLTIP_CLASSES } from "utils/chart_tooltip";

// Grouped bar chart used by the dashboard "money flow" widget: each month
// shows an income bar (green) and an expense bar (gray) side by side.
//
// A month is a tap target as a whole (both bars, the gap between them and its
// label): tapping one dispatches `bar-chart:select` with its dates, tapping the
// selected month again dispatches it with no detail. `selected` (the month's
// start date) dims the other months.

// Breathing room between neighbouring month labels before they read as touching.
const LABEL_GAP_PX = 8;

export default class extends Controller {
  static values = {
    data: Array,
    selected: { type: String, default: "" },
    currency: { type: String, default: "USD" },
    incomeLabel: { type: String, default: "Income" },
    expenseLabel: { type: String, default: "Expenses" },
    netLabel: { type: String, default: "Net" },
  };

  _resizeObserver = null;
  _installed = false;

  connect() {
    this._install();
    document.addEventListener("turbo:load", this._reinstall);
    this._resizeObserver = new ResizeObserver(() => this._reinstall());
    this._resizeObserver.observe(this.element);
  }

  disconnect() {
    this._teardown();
    document.removeEventListener("turbo:load", this._reinstall);
    this._resizeObserver?.disconnect();
  }

  selectedValueChanged() {
    if (this._installed) this._applySelection();
  }

  _reinstall = () => {
    this._teardown();
    this._install();
  };

  _teardown() {
    d3.select(this.element).selectAll("*").remove();
    this._installed = false;
  }

  _install() {
    const width = this.element.clientWidth;
    const height = this.element.clientHeight;
    const data = this.dataValue || [];

    if (width < 50 || height < 50 || data.length === 0) return;

    const margin = { top: 8, right: 4, bottom: 24, left: 4 };
    const innerWidth = width - margin.left - margin.right;
    const innerHeight = height - margin.top - margin.bottom;

    const svg = d3
      .select(this.element)
      .append("svg")
      .attr("width", width)
      .attr("height", height)
      .attr("viewBox", [0, 0, width, height]);

    const group = svg
      .append("g")
      .attr("transform", `translate(${margin.left},${margin.top})`);

    const series = ["income", "expense"];
    const seriesColor = {
      expense: "var(--color-gray-400)",
      income: "var(--color-success)",
    };

    // Many months (a multi-year range) get thinner gaps so the bars stay visible.
    const x0 = d3
      .scaleBand()
      .domain(data.map((d) => d.start_date))
      .range([0, innerWidth])
      .paddingInner(data.length > 24 ? 0.15 : 0.3)
      .paddingOuter(0.1);

    const x1 = d3
      .scaleBand()
      .domain(series)
      .range([0, x0.bandwidth()])
      .padding(data.length > 24 ? 0.05 : 0.15);

    const maxValue = d3.max(data, (d) => Math.max(d.income, d.expense)) || 1;
    const y = d3
      .scaleLinear()
      .domain([0, maxValue * 1.05])
      .range([innerHeight, 0]);
    // Floor tiny-but-nonzero bars at 2px so they stay visible.
    const barHeight = (v) => (v > 0 ? Math.max(2, innerHeight - y(v)) : 0);

    const tooltip = d3
      .select(this.element)
      .append("div")
      .attr(
        "class",
        `${CHART_TOOLTIP_CLASSES} opacity-0 top-0 pointer-events-none`,
      );

    const showTooltip = (event, month) => {
      const estimatedTooltipWidth = 200;
      const pageWidth = document.body.clientWidth;
      const tooltipX = event.pageX + 10;
      const overflowX = tooltipX + estimatedTooltipWidth - pageWidth;
      const adjustedX = overflowX > 0 ? event.pageX - overflowX - 20 : tooltipX;

      tooltip
        .html(this._tooltipTemplate(month))
        .style("opacity", 1)
        .style("left", `${adjustedX}px`)
        .style("top", `${event.pageY - 10}px`);
    };
    const hideTooltip = () => tooltip.style("opacity", 0);

    const monthGroups = group
      .selectAll("g.month")
      .data(data)
      .join("g")
      .attr("class", "month cursor-pointer")
      .attr("transform", (d) => `translate(${x0(d.start_date)},0)`)
      .on("mousemove", (event, d) => showTooltip(event, d))
      .on("mouseleave", hideTooltip)
      .on("click", (_event, d) => this._pick(d));

    // The whole column (plus half the gap either side) is the tap target, so a
    // thin bar or an empty month is still easy to hit on a phone.
    const gap = x0.step() - x0.bandwidth();
    monthGroups
      .append("rect")
      .attr("x", -gap / 2)
      .attr("y", 0)
      .attr("width", x0.step())
      .attr("height", innerHeight + margin.bottom)
      .attr("fill", "transparent");

    monthGroups
      .selectAll("rect.bar")
      .data((d) => series.map((key) => ({ key, value: d[key], month: d })))
      .join("rect")
      .attr("class", "bar")
      .attr("x", (d) => x1(d.key))
      .attr("y", (d) => innerHeight - barHeight(d.value))
      .attr("width", x1.bandwidth())
      .attr("height", (d) => barHeight(d.value))
      .attr("rx", Math.min(3, x1.bandwidth() / 2))
      .attr("fill", (d) => seriesColor[d.key]);

    const labels = monthGroups
      .append("text")
      .attr("x", x0.bandwidth() / 2)
      .attr("y", innerHeight + 16)
      .attr("text-anchor", "middle")
      .style("font-size", "12px")
      .text((d) => d.label);

    this._fitAxisLabels(labels, data, x0.step());

    this._monthGroups = monthGroups;
    this._labels = labels;
    this._installed = true;
    this._applySelection();
  }

  _pick(month) {
    const selected = this.selectedValue === month.start_date;
    this.dispatch("select", {
      detail: selected
        ? null
        : { startDate: month.start_date, endDate: month.end_date },
    });
  }

  // Selected month: full colour and a bold label; the others fade. With no
  // selection every month is full colour; partial months (clipped to the range)
  // read as provisional.
  _applySelection() {
    const selected = this.selectedValue;
    this._monthGroups.selectAll("rect.bar").attr("fill-opacity", (d) => {
      if (selected) return d.month.start_date === selected ? 1 : 0.3;
      return d.month.partial ? 0.5 : 1;
    });
    this._labels
      .attr("class", (d) =>
        d.start_date === selected
          ? "text-primary fill-current"
          : "text-secondary fill-current",
      )
      .style("font-weight", (d) => (d.start_date === selected ? 600 : 500));
  }

  // Month labels: full label, then the abbreviated one, then every k-th label
  // (counted back from the last month, so the newest always shows). Measured,
  // since label widths vary by locale, font and zoom.
  _fitAxisLabels(labels, data, step) {
    if (labels.empty()) return;

    const widest = () =>
      d3.max(labels.nodes(), (node) => node.getComputedTextLength()) || 0;
    if (widest() <= step - LABEL_GAP_PX) return;

    labels.text((d) => d.short_label ?? d.label);
    const every = Math.ceil((widest() + LABEL_GAP_PX) / step);
    if (every <= 1) return;

    const last = data.length - 1;
    labels.style("display", (_d, i) =>
      (last - i) % every === 0 ? null : "none",
    );
  }

  _tooltipTemplate(month) {
    const net = month.income - month.expense;
    const row = (color, label, value) => `
      <div class="flex items-center justify-between gap-4 text-primary font-medium tabular-nums">
        <span class="flex items-center gap-1.5">
          <span class="inline-block w-2 h-2 rounded-full" style="background-color: ${color};"></span>${label}
        </span>
        <span>${this._formatCurrency(value)}</span>
      </div>`;

    return `
      <div class="text-xs text-secondary mb-1">${month.month}</div>
      ${row("var(--color-success)", this.incomeLabelValue, month.income)}
      ${row("var(--color-gray-400)", this.expenseLabelValue, month.expense)}
      <div class="mt-1 pt-1 border-t border-secondary flex justify-between gap-4 text-xs tabular-nums ${net < 0 ? "text-destructive" : "text-success"}">
        <span>${this.netLabelValue}</span><span>${this._formatCurrency(net)}</span>
      </div>
    `;
  }

  _formatCurrency(value) {
    try {
      return new Intl.NumberFormat(undefined, {
        style: "currency",
        currency: this.currencyValue,
        maximumFractionDigits: 0,
      }).format(value);
    } catch {
      return value;
    }
  }
}
