import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { capPayout, capMaxPayout, creditUnits, perpMaxSize, quoteCap, parsePrint, wouldFreeze, WAD } from '../src/index.ts';

const V = JSON.parse(readFileSync(new URL('../../vectors/v1.json', import.meta.url), 'utf8'));
const B = (s: string | number): bigint => BigInt(s);

test('cap payout vectors', () => {
  for (const v of V.cap_payout) assert.equal(capPayout(B(v.units), B(v.strike), B(v.width), B(v.avg)), B(v.out));
});
test('cap max payout vectors', () => {
  for (const v of V.cap_max_payout) assert.equal(capMaxPayout(B(v.units), B(v.width), B(v.n)), B(v.out));
});
test('credit units vectors and exact value', () => {
  for (const v of V.credit_units) {
    const [u, b, d] = creditUnits(B(v.amount), B(v.price));
    assert.deepEqual([u, b, d].map(String), v.out);
    assert.equal(b + d, B(v.amount));
  }
});
test('quote vectors match python within 1e-9', () => {
  for (const v of V.quote_cap) assert.ok(Math.abs(quoteCap(v.in).fair - v.fair) < 1e-9, `${quoteCap(v.in).fair} vs ${v.fair}`);
});
test('perp leverage caps', () => {
  assert.equal(perpMaxSize(100n * WAD, 2n * WAD, 'speculator'), 100n * WAD);
  assert.equal(perpMaxSize(100n * WAD, 2n * WAD, 'hedger'), 50n * WAD);
});
test('parse print keeps wad exact and rejects unknown methodology', () => {
  const s = '{"inputs_root":"0x00","methodology":"tix-method/1","price_usd_per_iu":1.57,"price_wad":1579527409612114688,"providers":["a","b","c"],"status":"ok","tier":150,"ts":1}';
  assert.equal(parsePrint(s).price_wad, 1579527409612114688n);
  assert.throws(() => parsePrint(s.replace('tix-method/1', 'x')));
  assert.ok(wouldFreeze(WAD, 126n * WAD / 100n) && !wouldFreeze(WAD, 125n * WAD / 100n));
});
