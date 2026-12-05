// Retirement projection for the Retire page (this fork only). Pure functions, no DOM.
//
// Everything is in today's dollars and tax figures are assumed to keep pace with inflation. One step per year of age,
// starting from today's balances.
//
// Returns: each account holds a mix of stocks, bonds and cash (read from its holdings). While working it keeps that
// mix; over the `glide_years` before retiring it moves to the retirement mix (`retire_stocks`% stocks, the rest
// bonds), and stays there. The steady projection uses the expected return of each asset class; the Monte Carlo replays
// real 1928-2025 years (stocks, bonds, bills and inflation together), in five-year blocks so crashes and inflation
// spells keep their shape, shifted so each asset's average matches the expected returns (or as they happened).
//
// While working: take-home pay and the after-tax bonus (both rising by `raise` above inflation), plus deferred pay
// already earned as it comes due (after tax at the marginal rate), pay spending, kids and the IRA contribution; what's
// left goes to the brokerage account (or is drawn from it). The 401(k) (the employee amount with catch-ups from 50, plus
// the employer's match as a share of base pay) and the HSA (with its catch-up from 55) come out of pay before take-home;
// an HSA contribution above what pay already funds lowers take-home by its after-tax cost. Taxable dividends and interest are reinvested and taxed each year at the marginal
// rates of a gross pay worked back from take-home pay.
//
// In retirement, spending (each category at its retirement share), kids, health insurance before 65 (ACA: priced by
// income, Medicaid below 138% of the poverty line if the state expanded it) and any one-time purchase, less Social
// Security and the taxable account's dividends and interest, are drawn from the accounts in the order that avoids
// penalties, and each withdrawal also covers its own tax and its effect on health insurance:
//   before 59½ (counted from 60): brokerage, then Roth contributions and conversions older than five years, then
//     traditional money (10% penalty unless the rule of 55 applies), then the rest of the Roth (penalty, and tax on
//     earnings);
//   from 60: traditional up to the ladder amount first (to use the low brackets), then brokerage, the HSA (from 65,
//     as if spent on health), the rest of traditional, then Roth.
// The conversion ladder moves `ladder_amount` a year from traditional to Roth while retired before 60. From 75,
// required minimum distributions come out of traditional money; what isn't spent is reinvested in brokerage.
//
// Social Security is estimated from the pay history unless typed (socialSecurityBenefit), optionally cut to what
// the trust fund can pay from 2033.
//
// Taxes: 2026 federal brackets and deductions, capital-gains rates stacked on ordinary income, the 3.8% tax on
// investment income, tax on up to 85% of Social Security, and a flat state rate above the state's standard
// deduction (Social Security exempt, as in most states).

import { HISTORY } from "utils/historical_returns";

const TAX = {
  single: {
    deduction: 16100,
    ordinary: [ [ 12400, 0.10 ], [ 50400, 0.12 ], [ 105700, 0.22 ], [ 201775, 0.24 ], [ 256225, 0.32 ], [ 640600, 0.35 ], [ Infinity, 0.37 ] ],
    gains: [ [ 49450, 0 ], [ 545500, 0.15 ], [ Infinity, 0.20 ] ],
    niit: 200000,
    ss: [ 25000, 34000 ],
    medicare: 200000,
    household: 1,
  },
  married: {
    deduction: 32200,
    ordinary: [ [ 24800, 0.10 ], [ 100800, 0.12 ], [ 211400, 0.22 ], [ 403550, 0.24 ], [ 512450, 0.32 ], [ 768700, 0.35 ], [ Infinity, 0.37 ] ],
    gains: [ [ 98900, 0 ], [ 613700, 0.15 ], [ Infinity, 0.20 ] ],
    niit: 250000,
    ss: [ 32000, 44000 ],
    medicare: 250000,
    household: 2,
  },
};
const SS_WAGE_BASE = 184500;
// 2025 poverty guidelines (used for 2026 coverage), 48 states.
const POVERTY_LINE = [ 15650, 5500 ];
// ACA: share of income expected toward the benchmark plan, by income as a multiple of the poverty line (2026).
const ACA_SHARE = [ [ 1.0, 0.021 ], [ 1.33, 0.021 ], [ 1.33, 0.0314 ], [ 1.5, 0.0419 ], [ 2.0, 0.066 ], [ 2.5, 0.0844 ], [ 3.0, 0.0996 ], [ 4.0, 0.0996 ] ];
// IRS Uniform Lifetime Table divisors, ages 75-100.
const RMD_DIVISORS = [ 24.6, 23.7, 22.9, 22.0, 21.1, 20.2, 19.4, 18.5, 17.7, 16.8, 16.0, 15.2, 14.4, 13.7, 12.9, 12.2, 11.5, 10.8, 10.1, 9.5, 8.9, 8.4, 7.8, 7.3, 6.8, 6.4 ];
const RMD_AGE = 75;
const CATCH_UP = { from50: 8000, from60to63: 11250 };
const HSA_CATCH_UP = 1000; // from 55
// Social Security (2026): the yearly earnings cap by year, the benefit formula's bend points (monthly), the trust fund
// shortfall (Trustees 2025: retirement benefits payable at 77% from 2033), and the 401(k) limit by year (to work back
// gross pay, which includes 401(k) money).
const SS_WAGE_BASES = { 2010: 106800, 2011: 106800, 2012: 110100, 2013: 113700, 2014: 117000, 2015: 118500, 2016: 118500, 2017: 127200,
  2018: 128400, 2019: 132900, 2020: 137700, 2021: 142800, 2022: 147000, 2023: 160200, 2024: 168600, 2025: 176100, 2026: 184500 };
const SS_BEND_POINTS = [ 1286, 7749 ];
const SS_FULL_AGE = 67;
const SS_SHORTFALL = { year: 2033, paid: 0.77 };
const K401_LIMITS = { 2015: 18000, 2016: 18000, 2017: 18000, 2018: 18500, 2019: 19000, 2020: 19500, 2021: 19500, 2022: 20500,
  2023: 22500, 2024: 23000, 2025: 23500, 2026: 24500 };
const BUCKETS = [ "brokerage", "roth", "traditional", "hsa" ];
const ASSETS = [ "stocks", "bonds", "cash" ];

export const DEFAULTS = {
  age: 30, end_age: 95, retire_age: 45, filing: "single", state_tax: 3.99, state_deduction: null,
  brokerage: 0, brokerage_basis: 0, roth: 0, roth_contributions: 0, traditional: 0, hsa: 0,
  take_home: 0, bonus: 0, k401: 24500, k401_match: 4, roth_ira: 7500, backdoor: false, hsa_contribution: 4400, hsa_employer: 0, hsa_current: 0, hsa_cash: null, raise: 1,
  spending_now: {}, spending_retire: {},
  health: 8000, aca: true, medicaid: true,
  kids: [], kid_cost: 18000, college: false, college_cost: 25000,
  k529_balance: 0, k529_contribution: 0, k529_until: 17, state_529_deduction: 0,
  stocks_return: 9, bonds_return: 4.5, cash_return: 3.5, inflation: 3,
  retire_stocks: 70, glide_years: 5, history: "adjusted", withdrawal_rate: 4,
  dividend_yield: 1.3, interest_yield: 0.2,
  ladder: true, ladder_amount: 60000,
  ss_amount: null, ss_age: 67, ss_shortfall: true,
  purchase_amount: 0, purchase_age: 40,
  payouts: true, payout_tax: null,
};

const MC_PATHS = 500;
const SEARCH_PATHS = 250;
const SAFE_ODDS = 0.9;
const BLOCK_YEARS = 5;

// Taxes ------------------------------------------------------------------------------------------------------------

function progressive(amount, brackets, start = 0) {
  let tax = 0;
  let lower = 0;
  const end = start + amount;
  for (const [ upper, rate ] of brackets) {
    const from = Math.max(lower, start);
    const to = Math.min(upper, end);
    if (to > from) tax += (to - from) * rate;
    if (upper >= end) break;
    lower = upper;
  }
  return tax;
}

function bracketRate(amount, brackets) {
  for (const [ upper, rate ] of brackets) if (amount < upper) return rate;
  return brackets[brackets.length - 1][1];
}

function rules(p) {
  return TAX[p.filing] || TAX.single;
}

function stateDeduction(p) {
  return p.state_deduction ?? (p.filing === "married" ? 25500 : 12750);
}

function taxableSocialSecurity(ss, otherIncome, t) {
  if (ss <= 0) return 0;
  const provisional = otherIncome + ss / 2;
  const [ low, high ] = t.ss;
  if (provisional <= low) return 0;
  if (provisional <= high) return Math.min(0.5 * ss, 0.5 * (provisional - low));
  return Math.min(0.85 * ss, 0.85 * (provisional - high) + Math.min(0.5 * ss, 0.5 * (high - low)));
}

// Income tax for a year: `ordinary` (wages, interest, traditional withdrawals, conversions), `gains` (long-term gains
// and qualified dividends), `investment` (the part of both that is investment income), `ss` (Social Security).
export function incomeTax(p, { ordinary = 0, gains = 0, investment = 0, ss = 0 } = {}) {
  const t = rules(p);
  const ssTaxable = taxableSocialSecurity(ss, ordinary + gains, t);
  const ordinaryAll = ordinary + ssTaxable;
  const taxableOrdinary = Math.max(0, ordinaryAll - t.deduction);
  const unusedDeduction = Math.max(0, t.deduction - ordinaryAll);
  const taxableGains = Math.max(0, gains - unusedDeduction);
  const federal = progressive(taxableOrdinary, t.ordinary) + progressive(taxableGains, t.gains, taxableOrdinary);
  const magi = ordinaryAll + gains;
  const niit = 0.038 * Math.max(0, Math.min(investment, magi - t.niit));
  const state = (p.state_tax / 100) * Math.max(0, ordinary + gains - stateDeduction(p));
  return { total: federal + niit + state, magi: magi + (ss - ssTaxable) };
}

// Working years: gross pay worked back from take-home pay, and the marginal rates that follow from it.
export function workingTaxes(p, netPay, k401, hsa) {
  const t = rules(p);
  const net = (gross) => {
    const taxable = gross - k401 - hsa;
    const federal = progressive(Math.max(0, taxable - t.deduction), t.ordinary);
    const state = (p.state_tax / 100) * Math.max(0, taxable - stateDeduction(p));
    const wages = gross - hsa;
    const fica = 0.062 * Math.min(wages, SS_WAGE_BASE) + 0.0145 * wages + 0.009 * Math.max(0, wages - t.medicare);
    return gross - k401 - hsa - federal - state - fica;
  };
  let low = netPay;
  let high = netPay * 3 + k401 + hsa + 50000;
  for (let i = 0; i < 60; i++) {
    const mid = (low + high) / 2;
    if (net(mid) < netPay) low = mid; else high = mid;
  }
  const gross = (low + high) / 2;
  const taxable = Math.max(0, gross - k401 - hsa - t.deduction);
  const medicare = 0.0145 + (gross - hsa > t.medicare ? 0.009 : 0);
  const state = p.state_tax / 100;
  const niit = gross - k401 - hsa > t.niit ? 0.038 : 0;
  const federal = bracketRate(taxable, t.ordinary);
  return {
    gross,
    federal,
    ordinary: federal + state + niit,
    qualified: bracketRate(taxable, t.gains) + state + niit,
    pay: federal + state + medicare,
  };
}

// ACA premium for a year of early retirement, from income (modified AGI).
export function healthCost(p, magi, householdSize) {
  if (!p.aca) return p.health;
  const line = POVERTY_LINE[0] + POVERTY_LINE[1] * (householdSize - 1);
  const ratio = magi / line;
  if (p.medicaid && ratio < 1.38) return 0;
  if (ratio < 1 || ratio > 4) return p.health;
  let share = ACA_SHARE[ACA_SHARE.length - 1][1];
  for (let i = 1; i < ACA_SHARE.length; i++) {
    const [ x0, y0 ] = ACA_SHARE[i - 1];
    const [ x1, y1 ] = ACA_SHARE[i];
    if (ratio <= x1) {
      share = x1 === x0 ? y1 : y0 + ((ratio - x0) / (x1 - x0)) * (y1 - y0);
      break;
    }
  }
  return Math.min(p.health, share * magi);
}

// Social Security -------------------------------------------------------------------------------------------------

// Each year's earnings that count: the past from the pay history (gross worked back from take-home, 401(k) included
// since it's still taxed for Social Security), then the projection's own pay while working, nothing after. Past years
// are scaled to today's wage level by the earnings cap, which follows average wages.
export function socialSecurityRecord(p, retireAge, salaryGross, bonusGross) {
  const base = SS_WAGE_BASES[2026];
  // The past doesn't change between runs: work it out once per set of inputs.
  p._ssPast ??= (p.pay_years || []).map(({ year, net }) => {
    const cap = SS_WAGE_BASES[year] || base;
    // A year of real pay assumes the 401(k) was maxed (the plan's assumption); a token year (a student job) doesn't.
    const k401 = net > 5000 ? (K401_LIMITS[year] ?? p.k401) : 0;
    const gross = net > 0 ? workingTaxes(p, net, k401, 0).gross : 0;
    return { year, earnings: Math.min(gross, cap) * (base / cap), gross };
  });
  const record = [ ...p._ssPast ];
  const baseYear = p.year || new Date().getFullYear();
  for (let age = p.age, i = 0; age < retireAge; age++, i++) {
    const gross = (salaryGross + bonusGross) * Math.pow(1 + p.raise / 100, i);
    record.push({ year: baseYear + i, earnings: Math.min(gross, base), gross, future: true });
  }
  return record;
}

// Yearly benefit, in today's dollars, from a record of earnings: the best 35 years averaged per month, the 2026
// formula, then reduced (from 62) or raised (to 70) for the claiming age.
export function socialSecurityBenefit(record, claimAge) {
  const best = record.map((r) => r.earnings).sort((a, b) => b - a).slice(0, 35);
  const aime = best.reduce((s, v) => s + v, 0) / 420;
  const [ b1, b2 ] = SS_BEND_POINTS;
  const pia = 0.9 * Math.min(aime, b1) + 0.32 * Math.max(0, Math.min(aime, b2) - b1) + 0.15 * Math.max(0, aime - b2);
  const months = (claimAge - SS_FULL_AGE) * 12;
  let factor = 1;
  if (months < 0) {
    const early = -months;
    factor = 1 - Math.min(early, 36) * (5 / 900) - Math.max(0, early - 36) * (5 / 1200);
  } else if (months > 0) {
    factor = 1 + Math.min(months, 36) * (2 / 300);
  }
  return pia * 12 * factor;
}

// Inputs -----------------------------------------------------------------------------------------------------------

function kidsAt(p, year) {
  let cost = 0;
  let dependents = 0;
  for (const arrival of p.kids || []) {
    const kidAge = year - arrival;
    if (kidAge >= 0 && kidAge <= 17) { cost += p.kid_cost; dependents++; }
    else if (p.college && kidAge >= 18 && kidAge <= 21) { cost += p.college_cost; dependents++; }
  }
  return { cost, dependents };
}

export function spendingNow(p) {
  return Object.values(p.spending_now || {}).reduce((sum, v) => sum + (Number(v) || 0), 0);
}

export function spendingRetired(p) {
  return Object.entries(p.spending_now || {})
    .reduce((sum, [ name, v ]) => sum + (Number(v) || 0) * ((p.spending_retire?.[name] ?? 100) / 100), 0);
}

export function fiTarget(p, age, year) {
  const yearly = spendingRetired(p) + kidsAt(p, year).cost + (age < 65 ? p.health : 0);
  return yearly / (p.withdrawal_rate / 100);
}

function k401For(p, age) {
  if (age >= 60 && age <= 63) return p.k401 + CATCH_UP.from60to63;
  if (age >= 50) return p.k401 + CATCH_UP.from50;
  return p.k401;
}

// Each bucket's mix in a given year.
function mixFor(p, bucket, age, retireAge, balance = 0) {
  if (bucket === "hsa" && p.hsa_cash !== null && p.hsa_cash !== undefined) {
    // Invested except a cash minimum: stocks while working, the retirement mix after.
    const cash = balance > 0 ? Math.min(1, p.hsa_cash / balance) : 1;
    const invested = age >= retireAge ? mixFor({ ...p, hsa_cash: null, allocation: { hsa: { stocks: 1, bonds: 0, cash: 0 } } }, "hsa", age, retireAge) : { stocks: 1, bonds: 0, cash: 0 };
    return { stocks: invested.stocks * (1 - cash), bonds: invested.bonds * (1 - cash), cash: cash + invested.cash * (1 - cash) };
  }
  const now = p.allocation?.[bucket] || { stocks: 1, bonds: 0, cash: 0 };
  const target = { stocks: p.retire_stocks / 100, bonds: 1 - p.retire_stocks / 100, cash: 0 };
  if (age >= retireAge) return target;
  const glideStart = retireAge - p.glide_years;
  if (p.glide_years <= 0 || age < glideStart) return now;
  const f = (age - glideStart + 1) / (p.glide_years + 1);
  return { stocks: now.stocks + f * (target.stocks - now.stocks), bonds: now.bonds + f * (target.bonds - now.bonds), cash: now.cash + f * (target.cash - now.cash) };
}

// Market years: { stocks, bonds, cash, inflation } nominal, one per projected year.
function steadyMarket(p) {
  const year = { stocks: p.stocks_return / 100, bonds: p.bonds_return / 100, cash: p.cash_return / 100, inflation: p.inflation / 100 };
  return () => year;
}

const HISTORY_MEANS = (() => {
  const sum = [ 0, 0, 0, 0 ];
  for (const [ , s, b, t, i ] of HISTORY) { sum[0] += s; sum[1] += t; sum[2] += b; sum[3] += i; }
  return sum.map((v) => v / HISTORY.length);
})();

function historicalMarket(p, seed) {
  const random = mulberry32(seed);
  const shift = p.history === "as_it_happened"
    ? [ 0, 0, 0, 0 ]
    : [ p.stocks_return / 100 - HISTORY_MEANS[0], p.bonds_return / 100 - HISTORY_MEANS[1], p.cash_return / 100 - HISTORY_MEANS[2], p.inflation / 100 - HISTORY_MEANS[3] ];
  const years = [];
  return (i) => {
    while (years.length <= i) {
      const start = Math.floor(random() * HISTORY.length);
      for (let k = 0; k < BLOCK_YEARS; k++) {
        const [ , s, bills, bonds, infl ] = HISTORY[(start + k) % HISTORY.length];
        years.push({ stocks: s + shift[0], bonds: bonds + shift[1], cash: bills + shift[2], inflation: infl + shift[3] });
      }
    }
    return years[i];
  };
}

function mulberry32(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// Withdrawals ------------------------------------------------------------------------------------------------------

function startState(p, baseYear) {
  return {
    brokerage: p.brokerage,
    basis: Math.min(p.brokerage_basis, p.brokerage),
    traditional: p.traditional,
    hsa: p.hsa,
    roth: p.roth,
    rothContributions: Math.min(p.roth_contributions, p.roth),
    conversions: (p.roth_conversions || []).filter((c) => c.amount > 0).map((c) => ({ ...c })),
    // One 529 per child (an existing balance goes to the first); without children it waits, invested.
    k529: (p.kids || []).map((_, i) => ({ bal: i === 0 ? p.k529_balance : 0, basis: i === 0 ? p.k529_balance : 0 })),
    k529Spare: (p.kids || []).length ? 0 : p.k529_balance,
    baseYear,
  };
}

function total529(s) {
  return s.k529.reduce((sum, k) => sum + k.bal, 0) + s.k529Spare;
}

function total(s) {
  return s.brokerage + s.traditional + s.hsa + s.roth + total529(s);
}

// Plans withdrawals of `target` dollars without changing `s`.
function planDraw(s, target, ctx) {
  const { age, year, ladderFirst, ruleOf55 } = ctx;
  const early = age < 60;
  const draws = [];
  let remaining = target;
  let ordinary = 0;
  let gains = 0;
  let penalty = 0;

  const take = (key, available, onTake) => {
    if (remaining <= 0 || available <= 0) return;
    const amount = Math.min(available, remaining);
    remaining -= amount;
    draws.push([ key, amount ]);
    onTake?.(amount);
  };

  const gainShare = s.brokerage > 0 ? Math.max(0, 1 - s.basis / s.brokerage) : 0;
  const fromBrokerage = () => take("brokerage", s.brokerage, (a) => { gains += a * gainShare; });
  let tradTaken = 0;
  const fromTraditional = (cap = Infinity) => {
    take("traditional", Math.min(cap, s.traditional - tradTaken), (a) => {
      tradTaken += a;
      ordinary += a;
      if (early && !ruleOf55) penalty += a * 0.1;
    });
  };
  const seasoned = s.conversions.filter((c) => c.year + 5 <= year).reduce((sum, c) => sum + c.amount, 0);
  const unseasoned = s.conversions.filter((c) => c.year + 5 > year).reduce((sum, c) => sum + c.amount, 0);
  const earnings = Math.max(0, s.roth - s.rothContributions - seasoned - unseasoned);
  const fromRothBasis = () => take("roth", Math.min(s.roth, s.rothContributions + seasoned));
  const fromRothRest = () => {
    take("roth", Math.min(unseasoned, s.roth - s.rothContributions - seasoned), (a) => { if (early) penalty += a * 0.1; });
    take("roth", earnings, (a) => { if (early) { ordinary += a; penalty += a * 0.1; } });
  };
  const fromHsa = () => { if (age >= 65) take("hsa", s.hsa); };

  if (early) {
    fromBrokerage();
    fromRothBasis();
    fromHsa();
    fromTraditional();
    fromRothRest();
  } else {
    if (ladderFirst > 0) fromTraditional(ladderFirst);
    fromBrokerage();
    fromHsa();
    fromTraditional();
    fromRothBasis();
    fromRothRest();
  }

  return { draws, shortfall: Math.max(0, remaining), ordinary, gains, penalty };
}

function applyDraws(s, draws) {
  for (const [ key, amount ] of draws) {
    if (key === "brokerage") {
      const share = s.brokerage > 0 ? amount / s.brokerage : 0;
      s.basis -= s.basis * share;
      s.brokerage -= amount;
    } else if (key === "roth") {
      let left = amount;
      const fromContributions = Math.min(left, s.rothContributions);
      s.rothContributions -= fromContributions;
      left -= fromContributions;
      for (const c of s.conversions) {
        if (left <= 0) break;
        const used = Math.min(left, c.amount);
        c.amount -= used;
        left -= used;
      }
      s.conversions = s.conversions.filter((c) => c.amount > 0.5);
      s.roth -= amount;
    } else {
      s[key] -= amount;
    }
  }
}

// A retired year's withdrawals: `need` after tax and health insurance, with `income` already taxable that year
// (conversion, RMD, dividends, interest, Social Security). Solves for the gross withdrawal by iterating: each pass
// adds the tax and health cost the previous plan implies.
function retiredYear(s, need, income, ctx, p) {
  const tax = (plan) => incomeTax(p, {
    ordinary: income.ordinary + plan.ordinary,
    gains: income.gains + plan.gains,
    investment: income.investment + plan.gains,
    ss: income.ss,
  });
  const cost = (plan) => {
    const t = tax(plan);
    const health = ctx.age < 65 ? healthCost(p, t.magi, ctx.household) : 0;
    return { tax: t.total + plan.penalty, health };
  };

  let target = Math.max(0, need);
  let plan = planDraw(s, target, ctx);
  let c = cost(plan);
  for (let i = 0; i < 30; i++) {
    const next = Math.max(0, need + c.tax + c.health);
    const done = Math.abs(next - target) < 0.5 || plan.shortfall > 0;
    target = next;
    plan = planDraw(s, target, ctx);
    c = cost(plan);
    if (done) break;
  }
  applyDraws(s, plan.draws);
  const withdrawn = plan.draws.reduce((sum, [ , a ]) => sum + a, 0);
  return { shortfall: plan.shortfall, tax: c.tax - plan.penalty, penalty: plan.penalty, health: c.health, withdrawn, surplus: Math.max(0, -(need + c.tax + c.health)) };
}

function grow(s, p, age, retireAge, market, priceOnly, year) {
  const real = (mix) => {
    const nominal = mix.stocks * market.stocks + mix.bonds * market.bonds + mix.cash * market.cash;
    return (1 + nominal) / (1 + market.inflation) - 1;
  };
  for (const bucket of BUCKETS) {
    let rate = real(mixFor(p, bucket, age, retireAge, s[bucket]));
    if (bucket === "brokerage" && priceOnly) rate -= (p.dividend_yield + p.interest_yield) / 100;
    if (bucket === "roth") s.roth *= 1 + rate;
    else s[bucket] *= 1 + rate;
  }
  // 529s follow an age-based mix: mostly stocks for a baby, mostly bonds by college.
  (p.kids || []).forEach((arrival, i) => {
    const kidAge = year - arrival;
    const stocks = Math.min(0.9, Math.max(0.3, 0.9 - 0.6 * Math.max(0, kidAge) / 18));
    s.k529[i].bal *= 1 + real({ stocks, bonds: 1 - stocks, cash: 0 });
  });
  s.k529Spare *= 1 + real({ stocks: 0.6, bonds: 0.4, cash: 0 });
}

// A year of 529s: contributions (from birth to `k529_until`), college paid from the child's own 529 first (tax-free),
// and what's left after college moving to the next younger child, or, for the last one, withdrawn with tax and the 10%
// penalty on its growth. Returns the cash going in, the college it paid, and any cash coming back.
function year529(s, p, year, marginal) {
  let contributed = 0;
  let paid = 0;
  let back = 0;
  const kids = p.kids || [];
  kids.forEach((arrival, i) => {
    const kidAge = year - arrival;
    const k = s.k529[i];
    if (p.k529_contribution > 0 && kidAge >= 0 && kidAge <= p.k529_until) {
      k.bal += p.k529_contribution;
      k.basis += p.k529_contribution;
      contributed += p.k529_contribution;
    }
    if (p.college && kidAge >= 18 && kidAge <= 21 && k.bal > 0) {
      const pay = Math.min(k.bal, p.college_cost);
      k.basis -= k.basis * (pay / k.bal);
      k.bal -= pay;
      paid += pay;
    }
    if (kidAge === (p.college ? 22 : 18) && k.bal > 0.5) {
      const younger = kids.map((a, j) => [ a, j ]).filter(([ a ]) => a > arrival).sort((x, y) => x[0] - y[0])[0];
      if (younger) {
        s.k529[younger[1]].bal += k.bal;
        s.k529[younger[1]].basis += k.basis;
      } else {
        const earnings = Math.max(0, k.bal - k.basis);
        back += k.bal - earnings * (marginal + 0.1);
      }
      k.bal = 0;
      k.basis = 0;
    }
  });
  const stateSaving = Math.min(contributed, p.state_529_deduction) * (p.state_tax / 100);
  return { contributed, paid, back, stateSaving };
}

// One projection --------------------------------------------------------------------------------------------------

export function project(p, options = {}) {
  const baseYear = p.year || new Date().getFullYear();
  const retireAge = options.retireAge ?? p.retire_age;
  const market = options.market || steadyMarket(p);
  const detail = options.detail !== false;
  const ruleOf55 = retireAge >= 55;
  const t = rules(p);
  const s = startState(p, baseYear);
  const ages = [];
  const totals = [];
  const accounts = [];
  const targets = [];
  const spendNow = spendingNow(p);
  const spendRetired = spendingRetired(p);
  const working = workingTaxes(p, p.take_home + p.bonus, p.k401, p.hsa_current);
  const salary = workingTaxes(p, p.take_home, p.k401, p.hsa_current).gross;
  // Only what you put in yourself comes out of pay; the employer's part doesn't.
  const bonusGross = Math.max(0, working.gross - salary);
  const ssRecord = socialSecurityRecord(p, retireAge, salary, bonusGross);
  const ssEstimate = socialSecurityBenefit(ssRecord, p.ss_age);
  const ssYearly = p.ss_amount ?? ssEstimate;
  const hsaCost = (amount) => Math.max(0, amount - p.hsa_employer - p.hsa_current) * (1 - working.pay);
  const payoutTax = p.payout_tax ?? working.pay * 100;
  let depletedAge = null;
  let taxes = 0;
  let penalties = 0;
  let withdrawn = 0;
  let savingThisYear = 0;
  let firstHealth = null;
  let firstMatch = 0;
  let takeHome = p.take_home;
  let bonus = p.bonus || 0;

  for (let age = p.age, i = 0; age <= p.end_age; age++, i++) {
    const year = baseYear + i;
    if (detail) {
      ages.push(age);
      totals.push(Math.max(0, total(s)));
      accounts.push({ brokerage: s.brokerage, roth: s.roth, traditional: s.traditional, hsa: s.hsa, k529: total529(s) });
      targets.push(fiTarget(p, age, year));
    }
    if (age === p.end_age) break;
    if (depletedAge !== null) continue;

    const retired = age >= retireAge;
    const purchase = age === p.purchase_age ? p.purchase_amount : 0;
    const kids = kidsAt(p, year);
    const k529 = year529(s, p, year, retired ? 0.22 : working.ordinary);
    // What kids cost this year out of your own accounts: living costs and college not covered by a 529, plus 529
    // contributions, less the state tax a contribution saves and anything a 529 gives back.
    const kidsCost = kids.cost - k529.paid + k529.contributed - k529.stateSaving - k529.back;
    const yearMarket = market(i);
    const dividends = s.brokerage * p.dividend_yield / 100;
    const interest = s.brokerage * p.interest_yield / 100;

    if (!retired) {
      const match = (p.k401_match / 100) * salary * Math.pow(1 + p.raise / 100, i);
      const k401 = k401For(p, age) + match;
      const hsa = p.hsa_contribution + (age >= 55 && p.hsa_contribution > 0 ? HSA_CATCH_UP : 0);
      s.traditional += k401;
      s.hsa += hsa;
      s.roth += p.roth_ira;
      if (p.backdoor) s.conversions.push({ year, amount: p.roth_ira });
      else s.rothContributions += p.roth_ira;
      const payout = p.payouts ? (p.payout_schedule || []).filter((x) => x.year === year).reduce((sum, x) => sum + x.amount, 0) * (1 - payoutTax / 100) : 0;
      // Dividends and interest stay invested; their tax comes out of pay.
      const investmentTax = dividends * working.qualified + interest * working.ordinary;
      const surplus = takeHome + bonus + payout - hsaCost(hsa) - p.roth_ira - spendNow - kidsCost - purchase - investmentTax;
      if (i === 0) { savingThisYear = k401 + hsa + p.roth_ira + Math.max(0, surplus); firstMatch = match; }
      s.basis += dividends + interest;
      if (surplus >= 0) {
        s.brokerage += surplus;
        s.basis += surplus;
      } else {
        const r = retiredYear(s, -surplus, { ordinary: 0, gains: 0, investment: 0, ss: 0 }, { age, year, ladderFirst: 0, ruleOf55: false, household: t.household + kids.dependents }, p);
        if (r.shortfall > 0) depletedAge = age;
      }
      takeHome *= 1 + p.raise / 100;
      bonus *= 1 + p.raise / 100;
      grow(s, p, age, retireAge, yearMarket, false, year);
    } else {
      const ss = age >= p.ss_age ? ssYearly * (p.ss_shortfall && year >= SS_SHORTFALL.year ? SS_SHORTFALL.paid : 1) : 0;
      let ordinary = interest;
      let conversion = 0;
      if (p.ladder && age < 60 && s.traditional > 0) {
        conversion = Math.min(p.ladder_amount, s.traditional);
        s.traditional -= conversion;
        s.roth += conversion;
        s.conversions.push({ year, amount: conversion });
        ordinary += conversion;
      }
      let rmd = 0;
      if (age >= RMD_AGE && s.traditional > 0) {
        rmd = s.traditional / RMD_DIVISORS[Math.min(age - RMD_AGE, RMD_DIVISORS.length - 1)];
        s.traditional -= rmd;
        ordinary += rmd;
      }
      // Dividends and interest are paid out and spent first, with Social Security and any RMD.
      const cashIn = dividends + interest + ss + rmd;
      const need = spendRetired + kidsCost + purchase - cashIn;
      const ctx = { age, year, ladderFirst: p.ladder && age >= 60 ? Math.max(0, p.ladder_amount - rmd) : 0, ruleOf55, household: t.household + kids.dependents };
      const r = retiredYear(s, need, { ordinary, gains: dividends, investment: dividends + interest, ss }, ctx, p);
      if (r.surplus > 0) {
        s.brokerage += r.surplus;
        s.basis += r.surplus;
      }
      if (firstHealth === null && age < 65) firstHealth = r.health;
      taxes += r.tax;
      penalties += r.penalty;
      withdrawn += r.withdrawn + cashIn;
      if (r.shortfall > 0) depletedAge = age;
      grow(s, p, age, retireAge, yearMarket, true, year);
    }

    if (depletedAge !== null) {
      s.brokerage = s.traditional = s.hsa = s.roth = s.k529Spare = 0;
      for (const k of s.k529) k.bal = k.basis = 0;
    }
  }

  const retireIndex = retireAge - p.age;
  return {
    ages, totals, accounts, targets,
    depletedAge,
    atRetirement: totals[retireIndex] ?? null,
    savingThisYear,
    penalties,
    taxRate: withdrawn > 0 ? taxes / withdrawn : 0,
    fiAge: ages.find((age, k) => totals[k] >= targets[k]) ?? null,
    firstHealth: firstHealth ?? 0,
    spendRetired,
    spendNow,
    working,
    payoutTax,
    salary,
    match: firstMatch,
    ssEstimate,
    ssYearly,
    ssRecord,
  };
}

export function monteCarlo(p, retireAge = p.retire_age, paths = MC_PATHS, withBands = true) {
  const years = p.end_age - p.age + 1;
  const columns = withBands ? Array.from({ length: years }, () => []) : null;
  let successes = 0;
  for (let k = 0; k < paths; k++) {
    const run = project(p, { retireAge, market: historicalMarket(p, 1000 + k), detail: withBands });
    if (run.depletedAge === null) successes++;
    if (withBands) run.totals.forEach((v, i) => columns[i].push(v));
  }
  const result = { success: successes / paths };
  if (withBands) {
    const pick = (sorted, q) => sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))];
    result.bands = columns.map((col) => {
      col.sort((a, b) => a - b);
      return { p10: pick(col, 0.1), p25: pick(col, 0.25), p50: pick(col, 0.5), p75: pick(col, 0.75), p90: pick(col, 0.9) };
    });
  }
  return result;
}

export function earliestSteady(p) {
  for (let age = p.age + 1; age < p.end_age; age++) {
    if (project(p, { retireAge: age, detail: false }).depletedAge === null) return age;
  }
  return null;
}

export function earliestSafe(p) {
  let low = p.age + 1;
  let high = p.end_age - 1;
  if (monteCarlo(p, high, SEARCH_PATHS, false).success < SAFE_ODDS) return null;
  while (low < high) {
    const mid = Math.floor((low + high) / 2);
    if (monteCarlo(p, mid, SEARCH_PATHS, false).success >= SAFE_ODDS) high = mid;
    else low = mid + 1;
  }
  return low;
}

export { ASSETS };
