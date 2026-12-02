# inference-hedge

**TESTNET ONLY. No token. No mainnet. No real money. Not an offer of any financial product.**

A design prototype for hedging AI inference prices: a perp on a capability-tier inference price index, plus fully collateralized monthly caps (call spreads) written by GPU operators/providers, settled in cash or non-transferable credits.

> **Fixed-price caveat.** On FLOP testnet, inference settles at a fixed network price, so there is no live market price to index. Every price this repo produces is from a **seeded simulated feed** (each offer is labeled `SIMULATED`) or would come from an outside feed. Do not read testnet prints as market data.

## What's here
| Path | What |
|---|---|
| `index/` | Index service (Python). Tier rule: cheapest qualifying offer per provider, print = median of the 3 cheapest providers; breakers for <3 providers or >25% step; merkle root of inputs. `python -m tix_index print --sim` |
| `sdk/python`, `sdk/ts` | SDKs: parse prints, contract math (cap payout, collateral, credit units, perp size), indicative cap quotes. Shared golden vectors in `sdk/vectors/v1.json` |
| `contracts/` | Foundry. `IndexOracle` (keeper/guardian, step breaker, dispute window, period averages), `TixPerp` (isolated margin, pool counterparty, hedgers 1x / speculators 2x, two-step orders), `CapVault` (call-spread caps, full collateral), `CreditSettler` (cash or credits) |
| `contracts/script/Deploy.s.sol` | Refuses every chain except anvil (31337) and HyperEVM testnet (998) |
| `formal/money.qnt` | Quint model of the four money invariants |
| `SECURITY.md` | Internal security pass (not an audit) |

## Deployments
| Chain | Status |
|---|---|
| anvil local (31337) | Deployed, see `deployments/anvil-31337.json`. Local only, no explorer. |
| HyperEVM testnet (998) | Script ready (`COLLATERAL=<testnet token> forge script ... --chain-id 998`). **Not deployed**: the testnet deployer has no gas. |
| FLOP testnet | **Not deployable**: FLOP L1 has no general smart-contract runtime yet. |

## Tests
```
cd contracts && forge test        # 35 tests: unit + fuzz + invariant (perp margin/liquidation, cap payout, credits)
cd index && python -m pytest -q   # 7
cd sdk/python && python -m pytest -q tests   # 7
cd sdk/ts && npm test             # 6 (node >= 22.6, no deps)
cd formal && npx quint run money.qnt --main=money --invariant=all_inv --max-samples=20000 --max-steps=40
```

## Design results (from the seeded sim, seed 20261201, 3,000 paths)
Combined basket cap cut buyer CVaR95 from 1.330 to 1.154 (13%) for +4% mean cost. Perp-only hedging made tail cost worse (CVaR95 1.496) because buyer correlation to the tier index is only 0.33. Two of five pre-registered kill checks fired (K3, K5). These are model outputs under stated assumptions, not forecasts.

## License
MIT
