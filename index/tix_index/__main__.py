"""CLI: python -m tix_index print [--sim] [--ts N] [--offers FILE.json]  -> one JSON print on stdout."""
from __future__ import annotations

import argparse
import json
import sys
import time

from .method import Offer, compute_print
from .simfeed import offers_at


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="tix_index")
    sub = ap.add_subparsers(dest="cmd", required=True)
    pp = sub.add_parser("print")
    pp.add_argument("--tier", type=float, default=150)
    pp.add_argument("--ts", type=int, default=None)
    pp.add_argument("--sim", action="store_true", help="use the seeded simulated feed (testnet price is fixed)")
    pp.add_argument("--step", type=int, default=0)
    pp.add_argument("--offers", help="JSON list of Offer objects")
    a = ap.parse_args(argv)
    ts = a.ts if a.ts is not None else int(time.time())
    if a.sim:
        offers = offers_at(ts, step=a.step)
    elif a.offers:
        offers = [Offer(**o) for o in json.load(open(a.offers))]
    else:
        print("need --sim or --offers", file=sys.stderr)
        return 2
    print(compute_print(offers, a.tier, ts).to_json())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
