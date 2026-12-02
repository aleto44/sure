import { Controller } from "@hotwired/stimulus";
import * as d3 from "d3";
import { CHART_TOOLTIP_CLASSES } from "utils/chart_tooltip";

// Stacked spending bars for the dashboard's Spending widget: one bar per day,
// week or month of the dashboard's range, stacked by the categories that drove
// it, with the average as a dashed line. Tapping a bar opens its transactions.
// A bar's first tap on a touch screen shows its tooltip; the second opens it.
export default class extends Controller {
  static values = {
    data: Object,
    currency: { type: String, default: "USD" },
    totalLabel: { type: String, default: "Total" },
    averageLabel: { type: String, default: "Average" },
  };

  _resizeObserver = null;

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

  _reinstall = () => {
    this._teardown();
    this._install();
  };

  _teardown() {
    d3.select(this.element).selectAll("*").remove();
  }

  _install() {
    const width = this.element.clientWidth;
    const height = this.element.clientHeight;
    const { buckets = [], series = [], average = 0 } = this.dataValue || {};
    if (width < 50 || height < 50 || buckets.length === 0) return;

    const margin = { top: 8, right: 44, bottom: 22, left: 16 };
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

    const x = d3
      .scaleBand()
      .domain(buckets.map((_, i) => i))
      .range([0, innerWidth])
      .paddingInner(buckets.length > 40 ? 0.15 : 0.3)
      .paddingOuter(0.1);

    const maxTotal = d3.max(buckets, (b) => b.total) || 1;
    const y = d3
      .scaleLinear()
      .domain([0, Math.max(maxTotal, average) * 1.05])
      .nice(4)
      .range([innerHeight, 0]);

    // Gridlines and the amount axis on the right.
    group
      .append("g")
      .attr("transform", `translate(${innerWidth},0)`)
      .call(
        d3
          .axisRight(y)
          .ticks(4)
          .tickSize(-innerWidth)
          .tickFormat((v) => this._formatCompact(v)),
      )
      .call((g) => g.select(".domain").remove())
      .call((g) =>
        g
          .selectAll(".tick line")
          .attr("stroke", "var(--color-gray-500)")
          .attr("stroke-opacity", 0.2)
          .attr("stroke-dasharray", "2,3"),
      )
      .call((g) =>
        g
          .selectAll(".tick text")
          .attr("class", "text-secondary fill-current")
          .attr("x", 6)
          .style("font-size", "11px"),
      );

    const tooltip = d3
      .select(this.element)
      .append("div")
      .attr(
        "class",
        `${CHART_TOOLTIP_CLASSES} opacity-0 top-0 pointer-events-none`,
      );
    const showTooltip = (event, bucket) => {
      const estimatedWidth = 220;
      const pageWidth = document.body.clientWidth;
      const tooltipX = event.pageX + 10;
      const overflowX = tooltipX + estimatedWidth - pageWidth;
      tooltip
        .html(this._tooltipTemplate(bucket, series))
        .style("opacity", 1)
        .style(
          "left",
          `${overflowX > 0 ? event.pageX - overflowX - 20 : tooltipX}px`,
        )
        .style("top", `${event.pageY - 10}px`);
    };
    const hideTooltip = () => tooltip.style("opacity", 0);

    let touchedIndex = null;
    let lastPointer = null;
    const columns = group
      .selectAll("g.bucket")
      .data(buckets)
      .join("g")
      .attr("class", "bucket cursor-pointer")
      .attr("transform", (_, i) => `translate(${x(i)},0)`)
      .on("mousemove", (event, d) => showTooltip(event, d))
      .on("mouseleave", hideTooltip)
      .on("pointerdown", (event) => {
        lastPointer = event.pointerType;
      })
      .on("click", (event, d) => {
        const i = buckets.indexOf(d);
        // Touch: first tap shows the numbers, a second tap on the same bar opens it.
        if (lastPointer === "touch") {
          if (touchedIndex !== i) {
            touchedIndex = i;
            showTooltip(event, d);
            return;
          }
        }
        window.Turbo
          ? window.Turbo.visit(d.href)
          : (window.location.href = d.href);
      });

    const gap = x.step() - x.bandwidth();
    columns
      .append("rect")
      .attr("x", -gap / 2)
      .attr("width", x.step())
      .attr("height", innerHeight + margin.bottom)
      .attr("fill", "transparent");

    columns.each((bucket, _i, nodes) => {
      const column = d3.select(nodes[_i]);
      let base = 0;
      bucket.values.forEach((value, s) => {
        if (value <= 0) return;
        const top = base + value;
        column
          .append("rect")
          .attr("x", 0)
          .attr("width", x.bandwidth())
          .attr("y", y(top))
          .attr("height", Math.max(1, y(base) - y(top)))
          .attr("fill", series[s].color)
          .attr("fill-opacity", bucket.partial ? 0.55 : 1);
        base = top;
      });
    });

    if (average > 0) {
      group
        .append("line")
        .attr("x1", 0)
        .attr("x2", innerWidth)
        .attr("y1", y(average))
        .attr("y2", y(average))
        .attr("stroke", "var(--color-gray-400)")
        .attr("stroke-width", 1.5)
        .attr("stroke-dasharray", "5,4")
        .attr("pointer-events", "none");
    }

    const labels = columns
      .append("text")
      .attr("x", x.bandwidth() / 2)
      .attr("y", innerHeight + 15)
      .attr("text-anchor", "middle")
      .attr("class", "text-secondary fill-current")
      .style("font-size", "11px")
      .text((d) => d.label);
    this._fitLabels(labels, buckets, x.step());
  }

  // Full labels, then short ones, then every k-th (counted back from the newest).
  _fitLabels(labels, buckets, step) {
    if (labels.empty()) return;
    const widest = () =>
      d3.max(labels.nodes(), (n) => n.getComputedTextLength()) || 0;
    if (widest() <= step - 6) return;
    labels.text((d) => d.short_label);
    const every = Math.ceil((widest() + 6) / step);
    if (every <= 1) return;
    const last = buckets.length - 1;
    labels.style("display", (_d, i) =>
      (last - i) % every === 0 ? null : "none",
    );
  }

  _tooltipTemplate(bucket, series) {
    const rows = series
      .map((s, i) => [s, bucket.values[i]])
      .filter(([, value]) => value > 0)
      .reverse()
      .map(
        ([s, value]) => `
        <div class="flex items-center justify-between gap-4 tabular-nums">
          <span class="flex items-center gap-1.5 text-primary">
            <span class="inline-block w-2 h-2 rounded-full" style="background-color: ${s.color};"></span>${this._escape(s.name)}
          </span>
          <span class="text-primary">${this._formatCurrency(value)}</span>
        </div>`,
      )
      .join("");

    return `
      <div class="text-xs text-secondary mb-1">${this._escape(bucket.title)}</div>
      ${rows}
      <div class="mt-1 pt-1 border-t border-secondary flex justify-between gap-4 font-medium text-primary tabular-nums">
        <span>${this.totalLabelValue}</span><span>${this._formatCurrency(bucket.total)}</span>
      </div>
      <div class="flex justify-between gap-4 text-xs text-secondary tabular-nums">
        <span>${this.averageLabelValue}</span><span>${this._formatCurrency(this.dataValue.average)}</span>
      </div>
    `;
  }

  _escape(text) {
    const div = document.createElement("div");
    div.textContent = text ?? "";
    return div.innerHTML;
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

  _formatCompact(value) {
    try {
      return new Intl.NumberFormat(undefined, {
        style: "currency",
        currency: this.currencyValue,
        notation: "compact",
        maximumFractionDigits: 1,
      }).format(value);
    } catch {
      return value;
    }
  }
}
