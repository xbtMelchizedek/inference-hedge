// tixsdk (TypeScript). Mirrors sdk/python/tixsdk exactly; shared vectors in sdk/vectors/v1.json.
// TESTNET ONLY. No token. FLOP testnet inference settles at a fixed network price.
export const WAD = 10n ** 18n;
export const MAINT_BPS = 1667n;
export const MAX_LEV: Record<'speculator' | 'hedger', bigint> = { speculator: 2n, hedger: 1n };
export const METHODOLOGY = 'tix-method/1';

const min = (a: bigint, b: bigint): bigint => (a < b ? a : b);
const abs = (a: bigint): bigint => (a < 0n ? -a : a);

export function capMaxPayout(units: bigint, width: bigint, n: bigint): bigint {
  return (units * width * n + WAD - 1n) / WAD;
}

export function capPayout(units: bigint, strike: bigint, width: bigint, avg: bigint): bigint {
  if (avg <= strike) return 0n;
  return (units * min(avg - strike, width)) / WAD;
}

export function creditUnits(amount: bigint, price: bigint): [bigint, bigint, bigint] {
  const units = (amount * WAD) / price;
  const backing = (units * price) / WAD;
  return [units, backing, amount - backing];
}

export function perpMaxSize(margin: bigint, price: bigint, cls: 'speculator' | 'hedger' = 'speculator'): bigint {
  return (margin * MAX_LEV[cls] * WAD) / price;
}

export function wouldFreeze(prev: bigint, next: bigint): boolean {
  return abs(next - prev) * 10_000n > prev * 2500n;
}

function ncdf(x: number): number {
  // erfc via Numerical Recipes erfcc (max rel error 1.2e-7) is too loose for vectors; use series/continued fraction
  return 0.5 * erfc(-x / Math.SQRT2);
}

function erfc(x: number): number {
  // W. J. Cody rational approximations (double precision), as in common libm implementations.
  const z = Math.abs(x);
  let r: number;
  if (z < 0.5) {
    r = 1 - erfSmall(z);
  } else {
    // continued fraction (Lentz) for erfc, converges for z >= 0.5
    const t = z;
    let f = t, C = t, D = 0, a: number;
    const tiny = 1e-300;
    for (let i = 1; i < 500; i++) {
      a = i / 2;
      D = t + a * D; if (Math.abs(D) < tiny) D = tiny; D = 1 / D;
      C = t + a / C; if (Math.abs(C) < tiny) C = tiny;
      const delta = C * D; f *= delta;
      if (Math.abs(delta - 1) < 1e-16) break;
    }
    r = Math.exp(-z * z) / (Math.sqrt(Math.PI) * f);
  }
  return x >= 0 ? r : 2 - r;
}

function erfSmall(z: number): number {
  // Maclaurin series, converges fast for |z| < 0.5
  let sum = z, term = z;
  for (let n = 1; n < 60; n++) {
    term *= -z * z / n;
    const add = term / (2 * n + 1);
    sum += add;
    if (Math.abs(add) < 1e-18) break;
  }
  return (2 / Math.sqrt(Math.PI)) * sum;
}

function blackCall(f: number, k: number, vol: number, t: number): number {
  if (t <= 0 || vol <= 0) return Math.max(f - k, 0);
  const sd = vol * Math.sqrt(t);
  const d1 = (Math.log(f / k) + 0.5 * sd * sd) / sd;
  return f * ncdf(d1) - k * ncdf(d1 - sd);
}

export interface CapQuoteIn {
  spot: number; strike: number; width: number; units: number; months: number; vol: number;
  drift_per_year?: number; load?: number; start_month?: number;
}

export function quoteCap(q: CapQuoteIn): { fair: number; premium: number; perPeriod: number[]; maxPayout: number; indicative: true } {
  const drift = q.drift_per_year ?? 0, load = q.load ?? 0, start = q.start_month ?? 1;
  const per: number[] = [];
  for (let m = start; m < start + q.months; m++) {
    const t = (m - 0.5) / 12;
    const f = q.spot * Math.exp(drift * t);
    const v = m === start ? q.vol / Math.sqrt(3) : q.vol;
    per.push(q.units * (blackCall(f, q.strike, v, t) - blackCall(f, q.strike + q.width, v, t)));
  }
  const fair = per.reduce((a, b) => a + b, 0);
  return { fair, premium: fair * (1 + load), perPeriod: per, maxPayout: q.units * q.width * q.months, indicative: true };
}

export interface IndexPrint {
  tier: number; ts: number; status: 'ok' | 'insufficient'; price_wad: bigint | null;
  providers: string[]; inputs_root: string; methodology: string;
}

export function parsePrint(text: string): IndexPrint {
  // keep price_wad exact: read it as a string before JSON.parse loses precision
  const m = /"price_wad":(null|\d+)/.exec(text);
  const d = JSON.parse(text);
  if (d.methodology !== METHODOLOGY) throw new Error('unknown methodology');
  if (d.status !== 'ok' && d.status !== 'insufficient') throw new Error('bad status');
  const pw = m && m[1] !== 'null' ? BigInt(m[1]) : null;
  if (d.status === 'ok' && (pw === null || pw <= 0n)) throw new Error('bad price');
  return { tier: d.tier, ts: d.ts, status: d.status, price_wad: pw, providers: d.providers, inputs_root: d.inputs_root, methodology: d.methodology };
}
