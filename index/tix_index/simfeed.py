"""Simulated feed for testnet: FLOP testnet has a fixed inference price, so prints need a synthetic source.
Deterministic, seeded, labeled SIMULATED in every offer's `source`."""
from __future__ import annotations

import random

from .method import Offer

PROVIDERS = ("lab-a", "lab-b", "lab-c", "lab-d", "open-pool")


def offers_at(ts: int, seed: int = 20261201, step: int = 0) -> list[Offer]:
    rng = random.Random(seed * 1_000_003 + step)
    out = []
    for i, p in enumerate(PROVIDERS):
        base = 1.2 + 0.4 * i
        drift = 0.97 ** (step / 30)  # ~ -30%/yr in hourly steps of a 30-step month (illustrative)
        noise = 1 + rng.uniform(-0.04, 0.04)
        px = base * drift * noise
        out.append(Offer(p, f"{p}-m1", 152 + i, px * 0.6, px * 2.2, ts - 90 * 86400, "SIMULATED"))
    return out
