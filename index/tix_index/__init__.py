"""Capability-tier inference price index (methodology v1). Python stdlib only.

TESTNET CAVEAT: FLOP testnet inference settles at one fixed network price (Flop Labs, Dec 2 2026),
so testnet receipts carry no price signal. Prints come from public list prices or the simulated feed.
"""
from .method import Offer, Print, compute_print, merkle_root, METHODOLOGY_VERSION  # noqa: F401
