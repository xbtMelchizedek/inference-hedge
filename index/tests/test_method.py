import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from tix_index.method import Offer, compute_print, merkle_root, step_exceeds  # noqa: E402
from tix_index.simfeed import offers_at  # noqa: E402

T = 1_800_000_000
OLD = T - 60 * 86400


def o(p, m, s, i, out, listed=OLD):
    return Offer(p, m, s, i, out, listed)


def test_median_of_cheapest_three_providers():
    offers = [o("a", "a1", 155, 1, 4), o("b", "b1", 160, 2, 8), o("c", "c1", 151, 3, 12), o("d", "d1", 170, 4, 16)]
    pr = compute_print(offers, 150, T)
    assert pr.status == "ok" and pr.providers == ("a", "b", "c")
    assert pr.price_usd_per_iu == 0.75 * 2 + 0.25 * 8


def test_one_offer_per_provider_cheapest_wins():
    offers = [o("a", "a1", 155, 1, 4), o("a", "a2", 155, 0.5, 2), o("b", "b1", 160, 2, 8), o("c", "c1", 151, 3, 12)]
    pr = compute_print(offers, 150, T)
    assert pr.providers == ("a", "b", "c")
    assert pr.price_usd_per_iu == 3.5  # median of 0.875, 3.5, 5.25


def test_below_floor_and_unseasoned_excluded():
    offers = [o("a", "a1", 149, 1, 4), o("b", "b1", 160, 2, 8), o("c", "c1", 151, 3, 12),
              o("d", "d1", 170, 0.1, 0.1, listed=T - 86400)]
    pr = compute_print(offers, 150, T)
    assert pr.status == "insufficient" and pr.price_wad is None


def test_retired_model_rolls_without_splice():
    base = [o("a", "a1", 155, 1, 4), o("b", "b1", 160, 2, 8), o("c", "c1", 151, 3, 12), o("d", "d1", 170, 4, 16)]
    before = compute_print(base, 150, T)
    after = compute_print([x for x in base if x.model != "a1"], 150, T)
    assert after.status == "ok" and after.providers == ("b", "c", "d")
    assert after.price_usd_per_iu > before.price_usd_per_iu  # roll changes level, no chain-link


def test_merkle_root_order_independent_and_sensitive():
    a = [o("a", "a1", 155, 1, 4), o("b", "b1", 160, 2, 8)]
    assert merkle_root(a) == merkle_root(list(reversed(a)))
    assert merkle_root(a) != merkle_root([o("a", "a1", 155, 1, 4.01), a[1]])


def test_step_rule_matches_oracle():
    assert not step_exceeds(10**18, 125 * 10**16)
    assert step_exceeds(10**18, 125 * 10**16 + 1)
    assert step_exceeds(10**18, 74 * 10**16)


def test_simfeed_labeled_and_deterministic():
    a = offers_at(T, step=3)
    assert a == offers_at(T, step=3) and all(x.source == "SIMULATED" for x in a)
    pr = compute_print(a, 150, T)
    assert pr.status == "ok"
    json.loads(pr.to_json())
