"""Generate shared SDK vectors (python is the reference; TS must match)."""
import json, pathlib, sys
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "python"))
import tixsdk as t
W = t.WAD
cp = [dict(units=u, strike=s, width=w, avg=a) for u, s, w, a in [
    (100 * W, 2 * W, W, 25 * W // 10), (100 * W, 2 * W, W, 36 * W // 10), (100 * W, 2 * W, W, W),
    (3, 2 * W, W, 2 * W + 1), (10**24, 10**17, 3 * 10**17, 10**18 + 12345)]]
for v in cp: v["out"] = t.cap_payout(v["units"], v["strike"], v["width"], v["avg"])
mp = [dict(units=u, width=w, n=n) for u, w, n in [(100 * W, W, 3), (3, 1, 1), (10**18 + 1, 10**17 + 1, 12)]]
for v in mp: v["out"] = t.cap_max_payout(v["units"], v["width"], v["n"])
cu = [dict(amount=a, price=p) for a, p in [(50 * W, 25 * W // 10), (7, 3), (10**30, 10**17 + 3)]]
for v in cu: v["out"] = [str(x) for x in t.credit_units(v["amount"], v["price"])]
qc = [dict(spot=1.6, strike=2.0, width=1.0, units=100, months=12, vol=0.33),
      dict(spot=2.0, strike=2.0, width=0.5, units=10, months=3, vol=0.89, drift_per_year=-0.4)]
qv = [dict(**{"in": q}, fair=t.quote_cap(**q)["fair"]) for q in qc]
s = lambda xs: [{k: (str(v) if isinstance(v, int) and k != "n" else v) for k, v in x.items()} for x in xs]
out = dict(cap_payout=s(cp), cap_max_payout=s(mp), credit_units=s(cu), quote_cap=qv)
pathlib.Path(__file__).with_name("v1.json").write_text(json.dumps(out, indent=1))
