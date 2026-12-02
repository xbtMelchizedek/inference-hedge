"""Index methodology v1.

Unit: USD per IU, 1 IU = 750k input + 250k output tokens (3:1 blend).
1. Qualify: model score >= tier floor on the frozen benchmark snapshot named in the offer.
2. Seasoning: listed at least `seasoning_s` seconds (default 30 days).
3. One offer per provider: that provider's cheapest qualifying offer (caps any provider at 1/k).
4. Print: median of the k cheapest providers (default k=3).
5. Breaker: fewer than k providers -> no print (status "insufficient").
6. Inputs are committed with a sorted-leaf sha256 Merkle root published beside the print.
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass, asdict
from statistics import median

METHODOLOGY_VERSION = "tix-method/1"
WAD = 10**18


@dataclass(frozen=True)
class Offer:
    provider: str
    model: str
    score: float           # benchmark score on the frozen snapshot
    usd_per_m_in: float    # list price, USD per million input tokens
    usd_per_m_out: float   # list price, USD per million output tokens
    listed_at: int         # unix seconds
    source: str = ""       # URL or feed id

    def usd_per_iu(self) -> float:
        return 0.75 * self.usd_per_m_in + 0.25 * self.usd_per_m_out


@dataclass(frozen=True)
class Print:
    tier: int
    ts: int
    status: str                 # "ok" | "insufficient"
    price_usd_per_iu: float | None
    price_wad: int | None
    providers: tuple[str, ...]
    inputs_root: str
    methodology: str = METHODOLOGY_VERSION

    def to_json(self) -> str:
        d = asdict(self)
        d["providers"] = list(self.providers)
        return json.dumps(d, sort_keys=True, separators=(",", ":"))


def _leaf(o: Offer) -> bytes:
    body = json.dumps(asdict(o), sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(b"\x00" + body).digest()


def merkle_root(offers: list[Offer]) -> str:
    if not offers:
        return "0x" + "00" * 32
    level = sorted(_leaf(o) for o in offers)
    while len(level) > 1:
        if len(level) % 2:
            level.append(level[-1])
        level = [hashlib.sha256(b"\x01" + level[i] + level[i + 1]).digest() for i in range(0, len(level), 2)]
    return "0x" + level[0].hex()


def compute_print(offers: list[Offer], tier: float, ts: int, *, k: int = 3,
                  seasoning_s: int = 30 * 86400) -> Print:
    if k < 1:
        raise ValueError("k >= 1")
    best: dict[str, Offer] = {}
    for o in offers:
        if o.score < tier or ts - o.listed_at < seasoning_s or o.usd_per_iu() <= 0:
            continue
        cur = best.get(o.provider)
        if cur is None or (o.usd_per_iu(), o.model) < (cur.usd_per_iu(), cur.model):
            best[o.provider] = o
    root = merkle_root(offers)
    chosen = sorted(best.values(), key=lambda o: (o.usd_per_iu(), o.provider))[:k]
    if len(chosen) < k:
        return Print(int(tier), ts, "insufficient", None, None, tuple(sorted(best)), root)
    px = median(o.usd_per_iu() for o in chosen)
    return Print(int(tier), ts, "ok", px, int(round(px * WAD)), tuple(o.provider for o in chosen), root)


def step_exceeds(prev_wad: int, new_wad: int, max_step_bps: int = 2500) -> bool:
    """Mirror of IndexOracle's freeze rule: True if the print would go pending."""
    return abs(new_wad - prev_wad) * 10_000 > prev_wad * max_step_bps
