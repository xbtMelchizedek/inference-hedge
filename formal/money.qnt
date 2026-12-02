// Money invariants for the inference-hedge testnet contracts, as a Quint model.
// This is the formal layer Vibestack builds on (Quint specs); run with `quint run`.
// Integers stand in for WAD amounts (1 unit = 1e-2 USD, prices in cents per IU).
module money {
  // ---------------- state
  var price: int            // index price (cents/IU)
  var margin: int           // one trader's margin
  var pos: int             // signed position pos (IU)
  var entry: int
  var fund: int             // insurance fund (pool counterparty)
  var unpaid: int           // gains owed but not payable
  var held: int             // collateral the perp contract holds
  var capColl: int          // one cap's locked collateral
  var capPaid: int
  var settlerBacking: int
  var credits: int          // credit units booked (x price = value)
  var dust: int

  pure val MAINT_BPS = 1667
  pure val STRIKE = 200
  pure val WIDTH = 100
  pure val UNITS = 10
  pure val N = 3

  action init = all {
    price' = 200, margin' = 0, pos' = 0, entry' = 200, fund' = 500, unpaid' = 0, held' = 500,
    capColl' = UNITS * WIDTH * N, capPaid' = 0, settlerBacking' = 0, credits' = 0, dust' = 0,
  }

  def equity = margin + pos * (price - entry)
  def notional = if (pos >= 0) pos * price else -pos * price

  // mark to market against the fund (TixPerp._markToMarket)
  def mtmMargin = if (equity > margin) margin + (if (equity - margin > fund) fund else equity - margin) else equity
  def mtmFund = if (equity > margin) fund - (if (equity - margin > fund) fund else equity - margin) else fund + (margin - equity)
  def mtmUnpaid = if (equity > margin and equity - margin > fund) unpaid + (equity - margin - fund) else unpaid

  action deposit = nondet a = 1.to(100).oneOf() all {
    margin' = margin + a, held' = held + a,
    price' = price, pos' = pos, entry' = entry, fund' = fund, unpaid' = unpaid,
    capColl' = capColl, capPaid' = capPaid, settlerBacking' = settlerBacking, credits' = credits, dust' = dust,
  }

  action move = nondet step = (-20).to(20).oneOf() all {
    price' = mx(1, price + price * step / 100),
    margin' = margin, pos' = pos, entry' = entry, fund' = fund, unpaid' = unpaid, held' = held,
    capColl' = capColl, capPaid' = capPaid, settlerBacking' = settlerBacking, credits' = credits, dust' = dust,
  }

  pure def mx(a: int, b: int): int = if (a > b) a else b
  pure def ab(a: int): int = if (a >= 0) a else -a

  // trade: requires equity >= 0, then 2x leverage check after
  action trade = nondet d = (-10).to(10).oneOf() all {
    equity >= 0,
    ab(pos + d) * price <= 2 * mtmMargin,
    margin' = mtmMargin, fund' = mtmFund, unpaid' = mtmUnpaid, pos' = pos + d, entry' = price,
    price' = price, held' = held,
    capColl' = capColl, capPaid' = capPaid, settlerBacking' = settlerBacking, credits' = credits, dust' = dust,
  }

  // liquidation (TixPerp.liquidate): pool keeps margin minus liquidator fee
  action liquidate = all {
    pos != 0,
    equity * 10000 < notional * MAINT_BPS,
    val fee0 = notional / 100
    val fee1 = if (equity <= 0) 0 else (if (fee0 > equity) equity else fee0)
    val fee = if (fee1 > margin) margin else fee1
    all {
      fund' = fund + margin - fee, held' = held - fee, margin' = 0, pos' = 0, entry' = price,
      price' = price, unpaid' = unpaid,
      capColl' = capColl, capPaid' = capPaid, settlerBacking' = settlerBacking, credits' = credits, dust' = dust,
    }
  }

  // cap period settlement + credit booking (CapVault.settle -> CreditSettler.settle)
  action settleCap = all {
    val intrinsic = if (price <= STRIKE) 0 else (if (price - STRIKE > WIDTH) WIDTH else price - STRIKE)
    val pay0 = UNITS * intrinsic
    val pay = if (pay0 > capColl - capPaid) capColl - capPaid else pay0
    val units = pay / price
    val backing = units * price
    all {
      capPaid' = capPaid + pay, settlerBacking' = settlerBacking + backing, credits' = credits + units,
      dust' = dust + (pay - backing),
      price' = price, margin' = margin, pos' = pos, entry' = entry, fund' = fund, unpaid' = unpaid, held' = held,
      capColl' = capColl,
    }
  }

  action step = any { deposit, move, trade, liquidate, settleCap }

  // ---------------- invariants
  val capPayoutWithinCollateral = capPaid <= capColl
  val marginNeverNegative = margin >= 0 and fund >= 0
  val perpSolvent = held == margin + fund               // no bad debt beyond the fund: books == holdings
  val creditsEqualPayout = settlerBacking + dust == capPaid and settlerBacking <= capPaid
  val all_inv = capPayoutWithinCollateral and marginNeverNegative and perpSolvent and creditsEqualPayout
}
