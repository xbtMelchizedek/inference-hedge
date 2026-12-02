# Internal security pass (v0.1.0, Dec 1 2026 ET)

Not an audit. Testnet-only code. Findings from a self-review plus the Foundry fuzz/invariant suites and a Quint model.

## Fixed during review
1. **Liquidation fee underflow** - fee could exceed margin and revert, blocking liquidation. Fee is now capped at equity and at margin.
2. **Keeper front-running** - trades executed at the print already visible to the trader. Now two-step: `requestTrade` then `executeTrade` only at a print with `ts > order time`.
3. **Period-average manipulation** - late-pushed prints for a closed period. Only prints in the period open at block time count.

## Accepted for testnet (must change before anything real)
- **Single key holds every role** (owner, keeper, guardian, operator) in the deploy script. Mainnet would need separate keys, a multisig guardian, and a timelock on owner actions.
- **Keeper is trusted for price**. Mitigations: 25% step breaker (freezes tier, 24h dispute window), 2h staleness, merkle root of inputs on every print so anyone can recompute. A colluding keeper inside the 25% band is not stopped.
- **Frozen/stale oracle blocks exits** for up to 24h (no trade or liquidation without a fresh print). Deliberate: no trading on a disputed price.
- **Pool-as-counterparty insolvency**: winners' gains are capped by the insurance fund; any shortfall is recorded in `unpaidGains`, not paid. Losses can never exceed posted margin, so no bad debt hits the fund beyond margin.
- **Void periods**: a cap period with fewer than 12 prints is void after a 7-day grace, and its collateral returns to the writer. Buyers bear oracle-outage risk.
- **Overflow bounds**: math is 0.8.x checked; `units*width*n` assumes WAD-scale inputs below ~1e38 total. Writes are bounded to <= 12 periods.
- **Raw `approve`** from CapVault to CreditSettler on a fixed collateral token; fine for standard ERC20 / MockUSD, not for USDT-style tokens.
- **Credits** are a non-transferable ledger entry (not a token); redeemable by the operator against an off-chain receipt root, cash-out by holder after 30 days.

## What the tests prove
- Perp invariants: contract balance == total margin + insurance fund; margin sum and OI consistent; leverage <= class cap at entry (256 runs x 64 depth).
- Cap invariants: paid <= collateral per cap; sum locked == totalLocked == vault balance; settler balance == totalBacking.
- Fuzz: credit value + dust == payout; payout <= width x units.
- Quint model (`formal/money.qnt`): the four money invariants hold over 20,000 random 40-step traces. A mutant removing the payout cap was caught in 34 ms; a mutant removing the liquidation fee cap was NOT caught (the model is too abstract there; Foundry's test covers it).
