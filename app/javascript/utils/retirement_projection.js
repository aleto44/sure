// Retirement projection for the Retire page (this fork only). Pure functions, no DOM.
//
// Everything is in today's dollars: returns are real, (1 + nominal) / (1 + inflation) - 1, and tax brackets are
// assumed to keep pace with inflation. One step per year of age, starting from today's balances.
//
// While working: take-home pay and the after-tax bonus (both rising by `raise` above inflation) pay the Roth IRA
// contribution, spending and kids; what's left goes to the brokerage account (or is drawn from it). The 401(k) and HSA contributions come out of pay
// before take-home. Deferred pay (`payouts`, by calendar year) arrives while still working, after `payout_tax`.
//
// In retirement, spending (plus kids, health insurance before 65, a one-time purchase, minus Social Security) is drawn
// from the accounts in the order that avoids penalties, with the withdrawal also covering its own tax:
//   before 59½ (counted from 60): brokerage, then Roth contributions and conversions older than five years, then
//     traditional money (10% penalty unless the rule of 55 applies), then the rest of the Roth (penalty, and tax on
//     earnings);
//   from 60: traditional up to the ladder amount first (to use the low brackets), then brokerage, the HSA (from 65,
//     as if spent on health), the rest of traditional, then Roth.
// The conversion ladder moves `ladder_amount` a year from traditional to Roth while retired before 60 (taxed as income
// that year, spendable five years later).
//
// Not modelled: taxes on Social Security, required minimum distributions, state deductions, asset allocation.

const TAX = {
  single: {
    deduction: 16100,
    ordinary: [ [ 12400, 0.10 ], [ 50400, 0.12 ], [ 105700, 0.22 ], [ 201775, 0.24 ], [ 256225, 0.32 ], [ 640600, 0.35 ], [ Infinity, 0.37 ] ],
    gains: [ [ 49450, 0 ], [ 545500, 0.15 ], [ Infinity, 0.20 ] ],
  },
  married: {
    deduction: 32200,
    ordinary: [ [ 24800, 0.10 ], [ 100800, 0.12 ], [ 211400, 0.22 ], [ 403550, 0.24 ], [ 512450, 0.32 ], [ 768700, 0.35 ], [ Infinity, 0.37 ] ],
    gains: [ [ 98900, 0 ], [ 613700, 0.15 ], [ Infinity, 0.20 ] ],
  },
};

export const DEFAULTS = {
  age: 30, end_age: 95, retire_age: 45, filing: "single", state_tax: 4,
  brokerage: 0, brokerage_basis: 0, roth: 0, roth_contributions: 0, traditional: 0, hsa: 0,
  take_home: 0, bonus: 0, k401: 24500, roth_ira: 7500, hsa_contribution: 0, raise: 1,
  expenses: 60000, retire_spending: 100, health: 8000,
  kids: [], kid_cost: 18000, college: false, college_cost: 25000,
  return_working: 9, return_retired: 7, inflation: 3, volatility: 15, withdrawal_rate: 4,
  ladder: true, ladder_amount: 60000,
  ss_amount: 24000, ss_age: 67,
  purchase_amount: 0, purchase_age: 40,
  payouts: true, payout_tax: 40,
};

const MC_PATHS = 500;
const SEARCH_PATHS = 250;
const SAFE_ODDS = 0.9;

function progressive(amount, brackets, start = 0) {
  // Tax on the slice of income from `start` to `start + amount`.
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

export function incomeTax(ordinary, gains, p) {
  const t = TAX[p.filing] || TAX.single;
  const taxableOrdinary = Math.max(0, ordinary - t.deduction);
  const unusedDeduction = Math.max(0, t.deduction - ordinary);
  const taxableGains = Math.max(0, gains - unusedDeduction);
  const federal = progressive(taxableOrdinary, t.ordinary) + progressive(taxableGains, t.gains, taxableOrdinary);
  const state = (p.state_tax / 100) * Math.max(0, ordinary + gains - t.deduction);
  return federal + state;
}

function realRate(nominal, inflation) {
  return (1 + nominal / 100) / (1 + inflation / 100) - 1;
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

function normal(random) {
  const u = Math.max(random(), 1e-12);
  return Math.sqrt(-2 * Math.log(u)) * Math.cos(2 * Math.PI * random());
}

function kidsCost(p, year) {
  let cost = 0;
  for (const arrival of p.kids || []) {
    const kidAge = year - arrival;
    if (kidAge >= 0 && kidAge <= 17) cost += p.kid_cost;
    else if (p.college && kidAge >= 18 && kidAge <= 21) cost += p.college_cost;
  }
  return cost;
}

// Spending the FI target has to cover at `age`.
export function fiTarget(p, age, year) {
  const yearly = p.expenses * (p.retire_spending / 100) + kidsCost(p, year) + (age < 65 ? p.health : 0);
  return yearly / (p.withdrawal_rate / 100);
}

function startState(p, baseYear) {
  return {
    brokerage: p.brokerage,
    basis: Math.min(p.brokerage_basis, p.brokerage),
    traditional: p.traditional,
    hsa: p.hsa,
    roth: p.roth,
    rothContributions: Math.min(p.roth_contributions, p.roth),
    // [{ year, amount }] still in the Roth, oldest first
    conversions: (p.roth_conversions || []).filter((c) => c.amount > 0).map((c) => ({ ...c })),
    baseYear,
  };
}

function total(s) {
  return s.brokerage + s.traditional + s.hsa + s.roth;
}

// Plans withdrawals of `target` dollars without changing `s`. Returns what comes from where and the taxable amounts.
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
  const fromTraditional = (cap = Infinity) => {
    const already = draws.filter(([ k ]) => k === "traditional").reduce((sum, [ , a ]) => sum + a, 0);
    take("traditional", Math.min(cap, s.traditional - already), (a) => {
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
    take("roth", earnings, (a) => {
      if (early) { ordinary += a; penalty += a * 0.1; }
    });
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

// Draws `need` after tax (plus tax on `extraOrdinary`, e.g. a conversion). Solves for the gross withdrawal by
// iterating: each pass adds the tax the previous plan would owe.
function withdraw(s, need, extraOrdinary, ctx, p) {
  let target = need;
  let plan = planDraw(s, target, ctx);
  let tax = 0;
  for (let i = 0; i < 30; i++) {
    tax = incomeTax(extraOrdinary + plan.ordinary, plan.gains, p) + plan.penalty;
    const next = need + tax;
    if (Math.abs(next - target) < 0.5 || plan.shortfall > 0) {
      target = next;
      break;
    }
    target = next;
    plan = planDraw(s, target, ctx);
  }
  plan = planDraw(s, target, ctx);
  applyDraws(s, plan.draws);
  const withdrawn = plan.draws.reduce((sum, [ , a ]) => sum + a, 0);
  return { shortfall: plan.shortfall, tax, penalty: plan.penalty, withdrawn };
}

function grow(s, rate) {
  const factor = 1 + rate;
  const rothGain = s.roth * rate;
  s.brokerage *= factor;
  s.traditional *= factor;
  s.hsa *= factor;
  s.roth += rothGain;
}

// One full projection. `returns(index)` gives the real return for year `index` (0 = this year).
export function project(p, options = {}) {
  const baseYear = p.year || new Date().getFullYear();
  const retireAge = options.retireAge ?? p.retire_age;
  const returns = options.returns || ((i, retired) => (retired ? realRate(p.return_retired, p.inflation) : realRate(p.return_working, p.inflation)));
  const detail = options.detail !== false;
  const ruleOf55 = retireAge >= 55;
  const s = startState(p, baseYear);
  const ages = [];
  const totals = [];
  const accounts = [];
  const targets = [];
  let depletedAge = null;
  let taxes = 0;
  let penalties = 0;
  let withdrawn = 0;
  let savingThisYear = null;
  let takeHome = p.take_home;
  let bonus = p.bonus || 0;

  for (let age = p.age, i = 0; age <= p.end_age; age++, i++) {
    const year = baseYear + i;
    if (detail) {
      ages.push(age);
      totals.push(Math.max(0, total(s)));
      accounts.push({ brokerage: s.brokerage, roth: s.roth, traditional: s.traditional, hsa: s.hsa });
      targets.push(fiTarget(p, age, year));
    }
    if (age === p.end_age) break;

    const retired = age >= retireAge;
    const purchase = age === p.purchase_age ? p.purchase_amount : 0;
    const kids = kidsCost(p, year);

    if (depletedAge !== null) {
      grow(s, 0);
      continue;
    }

    if (!retired) {
      s.traditional += p.k401;
      s.hsa += p.hsa_contribution;
      s.roth += p.roth_ira;
      s.rothContributions += p.roth_ira;
      const payout = p.payouts ? (p.payout_schedule || []).filter((x) => x.year === year).reduce((sum, x) => sum + x.amount, 0) * (1 - p.payout_tax / 100) : 0;
      const surplus = takeHome + bonus - p.roth_ira - p.expenses - kids - purchase + payout;
      if (i === 0) savingThisYear = p.k401 + p.hsa_contribution + p.roth_ira + Math.max(0, surplus);
      if (surplus >= 0) {
        s.brokerage += surplus;
        s.basis += surplus;
      } else {
        const r = withdraw(s, -surplus, 0, { age, year, ladderFirst: 0, ruleOf55: false }, p);
        if (r.shortfall > 0) depletedAge = age;
      }
      takeHome *= 1 + p.raise / 100;
      bonus *= 1 + p.raise / 100;
    } else {
      const ss = age >= p.ss_age ? p.ss_amount : 0;
      const need = Math.max(0, p.expenses * (p.retire_spending / 100) + kids + (age < 65 ? p.health : 0) + purchase - ss);
      let conversion = 0;
      if (p.ladder && age < 60 && s.traditional > 0) {
        conversion = Math.min(p.ladder_amount, s.traditional);
        s.traditional -= conversion;
        s.roth += conversion;
        s.conversions.push({ year, amount: conversion });
      }
      const ctx = { age, year, ladderFirst: p.ladder && age >= 60 ? p.ladder_amount : 0, ruleOf55 };
      const r = withdraw(s, need, conversion, ctx, p);
      taxes += r.tax - r.penalty;
      penalties += r.penalty;
      withdrawn += r.withdrawn;
      if (r.shortfall > 0) depletedAge = age;
    }

    grow(s, returns(i, retired));
    if (depletedAge !== null) {
      s.brokerage = s.traditional = s.hsa = s.roth = 0;
    }
  }

  const retireIndex = retireAge - p.age;
  return {
    ages, totals, accounts, targets,
    depletedAge,
    atRetirement: totals[retireIndex] ?? null,
    savingThisYear: savingThisYear ?? 0,
    penalties,
    taxRate: withdrawn > 0 ? taxes / withdrawn : 0,
    fiAge: ages.find((age, k) => age < retireAge && totals[k] >= targets[k]) ?? null,
  };
}

function randomReturns(p, seed) {
  const random = mulberry32(seed);
  const working = realRate(p.return_working, p.inflation);
  const retired = realRate(p.return_retired, p.inflation);
  const shocks = [];
  return (i, isRetired) => {
    while (shocks.length <= i) shocks.push(normal(random));
    return (isRetired ? retired : working) + (p.volatility / 100) * shocks[i];
  };
}

export function monteCarlo(p, retireAge = p.retire_age, paths = MC_PATHS, withBands = true) {
  const years = p.end_age - p.age + 1;
  const columns = withBands ? Array.from({ length: years }, () => []) : null;
  let successes = 0;
  for (let k = 0; k < paths; k++) {
    const run = project(p, { retireAge, returns: randomReturns(p, 1000 + k), detail: withBands });
    if (run.depletedAge === null) successes++;
    if (withBands) run.totals.forEach((v, i) => columns[i].push(v));
  }
  const result = { success: successes / paths };
  if (withBands) {
    const pick = (sorted, q) => sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))];
    const bands = columns.map((col) => {
      col.sort((a, b) => a - b);
      return { p10: pick(col, 0.1), p25: pick(col, 0.25), p50: pick(col, 0.5), p75: pick(col, 0.75), p90: pick(col, 0.9) };
    });
    result.bands = bands;
  }
  return result;
}

export function earliestSteady(p) {
  for (let age = p.age; age < p.end_age; age++) {
    if (project(p, { retireAge: age, detail: false }).depletedAge === null) return age;
  }
  return null;
}

export function earliestSafe(p) {
  let low = p.age;
  let high = p.end_age - 1;
  if (monteCarlo(p, high, SEARCH_PATHS, false).success < SAFE_ODDS) return null;
  while (low < high) {
    const mid = Math.floor((low + high) / 2);
    if (monteCarlo(p, mid, SEARCH_PATHS, false).success >= SAFE_ODDS) high = mid;
    else low = mid + 1;
  }
  return low;
}
