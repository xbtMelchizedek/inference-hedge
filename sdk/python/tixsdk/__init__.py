"""tixsdk: one client for the inference-hedge testnet stack (index reads, cap quotes, contract math).

Integer helpers mirror the Solidity exactly (WAD = 1e18). Quotes are Black-76 call spreads per
monthly period and are indicative only. TESTNET ONLY. No token. FLOP testnet price is fixed.
"""
from __future__ import annotations

import json
import math
from dataclasses import dataclass

WAD = 10**18
MAINT_BPS = 1667
MAX_LEV = {"speculator": 2, "hedger": 1}
METHODOLOGY = "tix-method/1"


# ---- contract mirrors (exact integer math) ----
def cap_max_payout(units: int, width: int, n: int) -> int:
    return (units * width * n + WAD - 1) // WAD


def cap_payout(units: int, strike: int, width: int, avg: int) -> int:
    if avg <= strike:
        return 0
    return units * min(avg - strike, width) // WAD


def credit_units(amount: int, price: int) -> tuple[int, int, int]:
    """(units, backing, dust) exactly as CreditSettler books them."""
    units = amount * WAD // price
    backing = units * price // WAD
    return units, backing, amount - backing


def perp_max_size(margin: int, price: int, cls: str = "speculator") -> int:
    return margin * MAX_LEV[cls] * WAD // price


def perp_liquidation_price(size: int, entry: int, margin: int) -> int:
    """Price at which equity == maintenance (funding ignored). size>0 long, <0 short."""
    s = abs(size)
    if size > 0:  # margin + s(P-E) = m*s*P  ->  P = (s*E - margin) / (s*(1-m))
        num = s * entry - margin * WAD
        den = s * (10_000 - MAINT_BPS) // 10_000
        return max(0, num // den) if den else 0
    num = s * entry + margin * WAD  # margin - s(P-E) = m*s*P -> P = (margin + sE)/(s(1+m))
    den = s * (10_000 + MAINT_BPS) // 10_000
    return num // den


# ---- quotes (indicative) ----
def _ncdf(x: float) -> float:
    return 0.5 * math.erfc(-x / math.sqrt(2))


def _black_call(f: float, k: float, vol: float, t: float) -> float:
    if t <= 0 or vol <= 0:
        return max(f - k, 0.0)
    sd = vol * math.sqrt(t)
    d1 = (math.log(f / k) + 0.5 * sd * sd) / sd
    return f * _ncdf(d1) - k * _ncdf(d1 - sd)


def quote_cap(spot: float, strike: float, width: float, units: float, months: int,
              vol: float, drift_per_year: float = 0.0, load: float = 0.0, start_month: int = 1) -> dict:
    """Fair value of a strip of monthly call spreads on the period average, plus writer load.
    Average approximated at mid-period with vol scaled by 1/sqrt(3) (arithmetic-average rule of thumb)."""
    per = []
    for m in range(start_month, start_month + months):
        t = (m - 0.5) / 12
        f = spot * math.exp(drift_per_year * t)
        v = vol / math.sqrt(3) if m == start_month else vol
        per.append(units * (_black_call(f, strike, v, t) - _black_call(f, strike + width, v, t)))
    fair = sum(per)
    return {"fair": fair, "premium": fair * (1 + load), "per_period": per,
            "max_payout": units * width * months, "indicative": True}


# ---- index client ----
@dataclass(frozen=True)
class IndexPrint:
    tier: int
    ts: int
    status: str
    price_wad: int | None
    providers: tuple
    inputs_root: str
    methodology: str


def parse_print(text: str) -> IndexPrint:
    d = json.loads(text)
    if d.get("methodology") != METHODOLOGY:
        raise ValueError("unknown methodology")
    if d["status"] not in ("ok", "insufficient"):
        raise ValueError("bad status")
    if d["status"] == "ok" and (not isinstance(d["price_wad"], int) or d["price_wad"] <= 0):
        raise ValueError("bad price")
    return IndexPrint(d["tier"], d["ts"], d["status"], d["price_wad"], tuple(d["providers"]), d["inputs_root"],
                      d["methodology"])


def would_freeze(prev_wad: int, new_wad: int) -> bool:
    return abs(new_wad - prev_wad) * 10_000 > prev_wad * 2500
