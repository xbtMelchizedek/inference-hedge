import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import tixsdk as t  # noqa: E402

VEC = json.loads((pathlib.Path(__file__).resolve().parents[2] / "vectors" / "v1.json").read_text())
W = t.WAD


def test_vectors_integer():
    for v in VEC["cap_payout"]:
        assert t.cap_payout(int(v["units"]), int(v["strike"]), int(v["width"]), int(v["avg"])) == int(v["out"])
    for v in VEC["cap_max_payout"]:
        assert t.cap_max_payout(int(v["units"]), int(v["width"]), v["n"]) == int(v["out"])
    for v in VEC["credit_units"]:
        assert list(t.credit_units(int(v["amount"]), int(v["price"]))) == [int(x) for x in v["out"]]


def test_vectors_quote():
    for v in VEC["quote_cap"]:
        q = t.quote_cap(**v["in"])
        assert abs(q["fair"] - v["fair"]) < 1e-9


def test_payout_bounded_by_lock():
    for avg in range(0, 6 * W, W // 7):
        assert t.cap_payout(100 * W, 2 * W, W, avg) <= t.cap_max_payout(100 * W, W, 1)


def test_credit_value_exact():
    for amt, px in [(50 * W, 25 * W // 10), (7, 3), (10**30, 10**17 + 3)]:
        u, b, d = t.credit_units(amt, px)
        assert b + d == amt and b == u * px // W


def test_perp_limits_match_contract_tests():
    assert t.perp_max_size(100 * W, 2 * W, "speculator") == 100 * W
    assert t.perp_max_size(100 * W, 2 * W, "hedger") == 50 * W
    lp = t.perp_liquidation_price(100 * W, 2 * W, 100 * W)
    assert 1.1 * W < lp < 1.25 * W  # contract test: healthy at 1.28, liquidatable at 1.1


def test_quote_monotone_and_capped():
    a = t.quote_cap(1.6, 2.0, 1.0, 100, 12, 0.33)
    b = t.quote_cap(1.6, 2.4, 1.0, 100, 12, 0.33)
    assert a["fair"] > b["fair"] > 0 and a["fair"] <= a["max_payout"]


def test_parse_print_rejects_unknown():
    good = '{"inputs_root":"0x00","methodology":"tix-method/1","price_usd_per_iu":1.5,"price_wad":1500000000000000000,"providers":["a","b","c"],"status":"ok","tier":150,"ts":1}'
    assert t.parse_print(good).price_wad == 15 * W // 10
    try:
        t.parse_print(good.replace("tix-method/1", "x"))
        raise AssertionError
    except ValueError:
        pass
    assert t.would_freeze(W, 126 * W // 100) and not t.would_freeze(W, 125 * W // 100)
