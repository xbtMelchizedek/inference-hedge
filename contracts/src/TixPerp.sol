// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20, SafeTransfer} from "./IERC20.sol";
import {IndexOracle} from "./IndexOracle.sol";

/// @title TixPerp
/// @notice Perpetual on one capability-tier index. Isolated margin. The contract's insurance
///         fund is the counterparty to every position (pool model): trader losses flow into the
///         fund and trader gains are paid out of it, capped at what it holds, so the pool can
///         never owe more than it has. Funding accrues hourly against open-interest skew and is
///         also settled against the fund, which pays the side that rebalances it.
///         Leverage: hedger accounts max 1x, speculator accounts max 2x (sim kill check K5).
///         Orders are two-step: requestTrade() records intent, executeTrade() fills it at the
///         first index print timestamped after the request, so nobody can trade against a
///         print they have already seen (keeper front-running).
/// @dev TESTNET PROTOTYPE. Unaudited. Mark = oracle index (no order book).
contract TixPerp {
    using SafeTransfer for IERC20;

    uint256 internal constant WAD = 1e18;
    uint256 public constant MAINT_BPS = 1667; // 16.67% of notional
    uint256 public constant LIQ_FEE_BPS = 100; // 1% of notional, capped at remaining equity
    uint256 public constant FUNDING_K_PER_HOUR = 1e15; // 0.1%/h at 100% skew
    uint256 public constant MAX_FUNDING_PER_HOUR = 4e16; // 4%/h cap
    uint256 public constant HEDGER_MAX_LEV = 1;
    uint256 public constant SPEC_MAX_LEV = 2;

    enum Class {
        Speculator,
        Hedger
    }

    struct Position {
        int256 size; // IU units, 1e18; >0 long, <0 short
        uint256 margin; // collateral units
        uint256 entry; // index price at last mark-to-market
        int256 fundingIdx; // cumFunding at last mark-to-market
        Class cls;
    }

    IERC20 public immutable collateral;
    IndexOracle public immutable oracle;
    uint256 public immutable tierId;

    struct Order {
        int256 sizeDelta;
        uint256 withdraw;
        uint64 time;
        bool live;
    }

    mapping(address => Position) public positions;
    mapping(address => Order) public orders;
    uint256 public totalMargin;
    uint256 public insuranceFund;
    uint256 public longOI;
    uint256 public shortOI;
    /// @dev Collateral per 1e18 size paid by longs to the pool (negative = pool pays longs).
    int256 public cumFunding;
    uint256 public lastFundingTs;
    uint256 public lastFundingPrice;
    /// @dev Gains a winner was owed but the fund could not pay (should stay 0 when funded).
    uint256 public unpaidGains;

    event Trade(address indexed who, int256 sizeDelta, int256 newSize, uint256 price, uint256 margin);
    event Liquidated(address indexed who, address indexed by, int256 size, uint256 price, int256 equity, uint256 fee);
    event Funding(int256 ratePerHourWad, int256 cumFunding);
    event InsuranceDeposit(address indexed from, uint256 amount);

    error Leverage();
    error Underwater();
    error NotLiquidatable();
    error ClassLocked();
    error Zero();
    error NoOrder();
    error TooEarly();

    constructor(IERC20 collateral_, IndexOracle oracle_, uint256 tierId_) {
        collateral = collateral_;
        oracle = oracle_;
        tierId = tierId_;
        lastFundingTs = block.timestamp;
    }

    // ---------------------------------------------------------------- views
    function maxLeverage(Class c) public pure returns (uint256) {
        return c == Class.Hedger ? HEDGER_MAX_LEV : SPEC_MAX_LEV;
    }

    function notional(int256 size, uint256 price) public pure returns (uint256) {
        uint256 s = size >= 0 ? uint256(size) : uint256(-size);
        return s * price / WAD;
    }

    /// @notice margin + price PnL + funding PnL at `price`, using the stored funding index
    ///         plus any funding not yet accrued.
    function equityAt(address who, uint256 price) public view returns (int256) {
        Position storage p = positions[who];
        return _equity(p, price, cumFunding + _pendingFunding());
    }

    function _equity(Position storage p, uint256 price, int256 cumF) internal view returns (int256) {
        int256 pricePnl = p.size * (int256(price) - int256(p.entry)) / int256(WAD);
        int256 fundPnl = -(p.size * (cumF - p.fundingIdx)) / int256(WAD);
        return int256(p.margin) + pricePnl + fundPnl;
    }

    function fundingRatePerHour() public view returns (int256) {
        uint256 oi = longOI + shortOI;
        if (oi == 0) return 0;
        int256 skew = int256(longOI) - int256(shortOI);
        int256 r = skew * int256(FUNDING_K_PER_HOUR) / int256(oi);
        int256 cap = int256(MAX_FUNDING_PER_HOUR);
        return r > cap ? cap : (r < -cap ? -cap : r);
    }

    function _pendingFunding() internal view returns (int256) {
        if (lastFundingPrice == 0) return 0;
        uint256 dt = block.timestamp - lastFundingTs;
        return fundingRatePerHour() * int256(lastFundingPrice) * int256(dt) / int256(3600 * WAD);
    }

    // ---------------------------------------------------------------- funding
    function accrue() public {
        int256 add = _pendingFunding();
        if (add != 0) {
            cumFunding += add;
            emit Funding(fundingRatePerHour(), cumFunding);
        }
        lastFundingTs = block.timestamp;
    }

    // ---------------------------------------------------------------- user actions
    function depositInsurance(uint256 amount) external {
        if (amount == 0) revert Zero();
        collateral.safeTransferFrom(msg.sender, address(this), amount);
        insuranceFund += amount;
        emit InsuranceDeposit(msg.sender, amount);
    }

    /// @notice Choose account class. Only while flat. Hedger = 1x cap.
    function setClass(Class c) external {
        Position storage p = positions[msg.sender];
        if (p.size != 0) revert ClassLocked();
        p.cls = c;
    }

    function addMargin(uint256 amount) external {
        if (amount == 0) revert Zero();
        collateral.safeTransferFrom(msg.sender, address(this), amount);
        positions[msg.sender].margin += amount;
        totalMargin += amount;
    }

    /// @notice Record a size change and/or margin withdrawal. Filled by executeTrade at the next print.
    function requestTrade(int256 sizeDelta, uint256 withdraw) external {
        if (sizeDelta == 0 && withdraw == 0) revert Zero();
        orders[msg.sender] = Order(sizeDelta, withdraw, uint64(block.timestamp), true);
    }

    function cancelOrder() external {
        delete orders[msg.sender];
    }

    /// @notice Anyone may fill a live order once a fresh print newer than the request exists.
    function executeTrade(address who) external {
        Order memory o = orders[who];
        if (!o.live) revert NoOrder();
        (uint256 price, uint256 ts) = oracle.freshPrint(tierId);
        if (ts <= o.time) revert TooEarly();
        delete orders[who];
        _trade(who, o.sizeDelta, o.withdraw, price);
    }

    /// @dev Marks the position to market against the fund, then applies the change.
    function _trade(address who, int256 sizeDelta, uint256 withdraw, uint256 price) internal {
        accrue();
        lastFundingPrice = price;
        Position storage p = positions[who];
        _markToMarket(p, price);

        int256 oldSize = p.size;
        int256 newSize = oldSize + sizeDelta;
        _updateOI(oldSize, newSize);
        p.size = newSize;

        if (withdraw > 0) {
            if (withdraw > p.margin) revert Underwater();
            p.margin -= withdraw;
            totalMargin -= withdraw;
        }
        uint256 n = notional(newSize, price);
        if (n > p.margin * maxLeverage(p.cls)) revert Leverage();
        if (newSize == 0 && p.margin == 0) delete positions[who];

        if (withdraw > 0) collateral.safeTransfer(who, withdraw);
        emit Trade(who, sizeDelta, newSize, price, p.margin);
    }

    function liquidate(address who) external {
        uint256 price = oracle.priceFresh(tierId);
        accrue();
        lastFundingPrice = price;
        Position storage p = positions[who];
        int256 size = p.size;
        if (size == 0) revert NotLiquidatable();
        int256 eq = _equity(p, price, cumFunding);
        uint256 n = notional(size, price);
        if (eq >= int256(n * MAINT_BPS / 10_000)) revert NotLiquidatable();

        uint256 fee;
        uint256 margin = p.margin;
        _updateOI(size, 0);
        totalMargin -= margin;
        if (eq <= 0) {
            // Whole margin goes to the pool; the loss beyond margin is simply not collected.
            insuranceFund += margin;
        } else {
            uint256 e = uint256(eq);
            fee = n * LIQ_FEE_BPS / 10_000;
            if (fee > e) fee = e;
            if (fee > margin) fee = margin;
            // pool receives margin minus what it owes back (e - fee stays with pool too:
            // a liquidated trader forfeits remaining equity to the pool and the liquidator).
            insuranceFund += margin - fee;
        }
        delete positions[who];
        if (fee > 0) collateral.safeTransfer(msg.sender, fee);
        emit Liquidated(who, msg.sender, size, price, eq, fee);
    }

    // ---------------------------------------------------------------- internals
    /// @dev Realize PnL against the fund. Gains are capped by the fund; losses are capped by
    ///      margin (a position whose loss exceeds margin must be liquidated, not traded).
    function _markToMarket(Position storage p, uint256 price) internal {
        if (p.size != 0) {
            int256 eq = _equity(p, price, cumFunding);
            if (eq < 0) revert Underwater();
            uint256 e = uint256(eq);
            if (e > p.margin) {
                uint256 gain = e - p.margin;
                if (gain > insuranceFund) {
                    unpaidGains += gain - insuranceFund;
                    gain = insuranceFund;
                }
                insuranceFund -= gain;
                p.margin += gain;
                totalMargin += gain;
            } else if (e < p.margin) {
                uint256 loss = p.margin - e;
                p.margin -= loss;
                totalMargin -= loss;
                insuranceFund += loss;
            }
        }
        p.entry = price;
        p.fundingIdx = cumFunding;
    }

    function _updateOI(int256 oldSize, int256 newSize) internal {
        if (oldSize > 0) longOI -= uint256(oldSize);
        else if (oldSize < 0) shortOI -= uint256(-oldSize);
        if (newSize > 0) longOI += uint256(newSize);
        else if (newSize < 0) shortOI += uint256(-newSize);
    }
}
