// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20, SafeTransfer} from "./IERC20.sol";
import {IndexOracle} from "./IndexOracle.sol";
import {CreditSettler} from "./CreditSettler.sol";

/// @title CapVault
/// @notice Fully collateralized caps on inference spend. A cap is a monthly strip of call
///         spreads on a tier index: each period pays units * min(max(avg - strike, 0), width).
///         The writer locks the maximum possible payout (units * width * periods) up front, so
///         payouts can never exceed collateral. The buyer pays the premium straight to the writer.
///         Each period settles on the oracle's period average through CreditSettler (cash or
///         inference credits). A period with too few prints after GRACE settles at zero.
/// @dev TESTNET PROTOTYPE. Unaudited. Caps reference one oracle tier; a provider-basket cap is
///      a separate tier id published by the same index service.
contract CapVault {
    using SafeTransfer for IERC20;

    uint256 internal constant WAD = 1e18;
    uint256 public constant MIN_PRINTS = 12;
    uint256 public constant GRACE = 7 days;
    uint256 public constant MAX_PERIODS = 12;

    struct Cap {
        address writer;
        address buyer;
        uint64 tierId;
        uint32 startPeriod;
        uint8 nPeriods;
        uint8 settled;
        CreditSettler.Mode mode;
        bool closed; // cancelled or fully settled and released
        uint128 strike;
        uint128 width;
        uint128 units;
        uint128 premium;
        uint256 collateral;
        uint256 paid;
    }

    IERC20 public immutable collateral;
    IndexOracle public immutable oracle;
    CreditSettler public immutable settler;

    Cap[] internal _caps;
    uint256 public totalLocked; // sum over open caps of collateral - paid

    event Written(uint256 indexed id, address indexed writer, uint256 collateral);
    event Bought(uint256 indexed id, address indexed buyer, uint256 premium, CreditSettler.Mode mode);
    event Cancelled(uint256 indexed id);
    event PeriodSettled(uint256 indexed id, uint256 period, uint256 avg, uint256 payout, bool voided);
    event Released(uint256 indexed id, uint256 amount);

    error BadArgs();
    error NotWriter();
    error Taken();
    error Started();
    error Closed();
    error NothingToSettle();

    constructor(IERC20 collateral_, IndexOracle oracle_, CreditSettler settler_) {
        collateral = collateral_;
        oracle = oracle_;
        settler = settler_;
    }

    function caps(uint256 id) external view returns (Cap memory) {
        return _caps[id];
    }

    function capCount() external view returns (uint256) {
        return _caps.length;
    }

    function maxPayout(uint256 units, uint256 width, uint256 n) public pure returns (uint256) {
        // round up so the lock always covers the payout
        uint256 per = units * width;
        return (per * n + WAD - 1) / WAD;
    }

    function write(
        uint64 tierId,
        uint128 strike,
        uint128 width,
        uint128 units,
        uint32 startPeriod,
        uint8 nPeriods,
        uint128 premium
    ) external returns (uint256 id) {
        if (strike == 0 || width == 0 || units == 0 || nPeriods == 0 || nPeriods > MAX_PERIODS) revert BadArgs();
        if (startPeriod <= oracle.currentPeriod()) revert Started();
        uint256 c = maxPayout(units, width, nPeriods);
        if (c == 0) revert BadArgs();
        collateral.safeTransferFrom(msg.sender, address(this), c);
        id = _caps.length;
        _caps.push(
            Cap({
                writer: msg.sender,
                buyer: address(0),
                tierId: tierId,
                startPeriod: startPeriod,
                nPeriods: nPeriods,
                settled: 0,
                mode: CreditSettler.Mode.Cash,
                closed: false,
                strike: strike,
                width: width,
                units: units,
                premium: premium,
                collateral: c,
                paid: 0
            })
        );
        totalLocked += c;
        emit Written(id, msg.sender, c);
    }

    function cancel(uint256 id) external {
        Cap storage k = _caps[id];
        if (msg.sender != k.writer) revert NotWriter();
        if (k.buyer != address(0)) revert Taken();
        if (k.closed) revert Closed();
        k.closed = true;
        uint256 amt = k.collateral;
        totalLocked -= amt;
        collateral.safeTransfer(k.writer, amt);
        emit Cancelled(id);
    }

    function buy(uint256 id, CreditSettler.Mode mode) external {
        Cap storage k = _caps[id];
        if (k.closed) revert Closed();
        if (k.buyer != address(0)) revert Taken();
        if (k.startPeriod <= oracle.currentPeriod()) revert Started();
        k.buyer = msg.sender;
        k.mode = mode;
        if (k.premium > 0) collateral.safeTransferFrom(msg.sender, k.writer, k.premium);
        emit Bought(id, msg.sender, k.premium, mode);
    }

    function payoutFor(Cap memory k, uint256 avg) public pure returns (uint256) {
        if (avg <= k.strike) return 0;
        uint256 intrinsic = avg - k.strike;
        if (intrinsic > k.width) intrinsic = k.width;
        return uint256(k.units) * intrinsic / WAD;
    }

    /// @notice Settle every closed, unsettled period of a bought cap; release the rest at the end.
    function settle(uint256 id) external {
        Cap storage k = _caps[id];
        if (k.closed || k.buyer == address(0)) revert Closed();
        uint256 done;
        while (k.settled < k.nPeriods) {
            uint256 period = uint256(k.startPeriod) + k.settled;
            uint256 end = oracle.periodEnd(period);
            if (block.timestamp < end) break;
            uint256 avg;
            bool voided;
            try oracle.periodAverage(k.tierId, period, MIN_PRINTS) returns (uint256 a) {
                avg = a;
            } catch {
                if (block.timestamp < end + GRACE) break; // wait for the dispute/grace window
                voided = true;
            }
            uint256 pay = voided ? 0 : payoutFor(k, avg);
            uint256 room = k.collateral - k.paid;
            if (pay > room) pay = room; // unreachable by construction; defensive
            k.settled += 1;
            done += 1;
            if (pay > 0) {
                k.paid += pay;
                totalLocked -= pay;
                collateral.approve(address(settler), pay);
                settler.settle(k.buyer, pay, k.mode, avg);
            }
            emit PeriodSettled(id, period, avg, pay, voided);
        }
        if (k.settled == k.nPeriods) {
            k.closed = true;
            uint256 rest = k.collateral - k.paid;
            totalLocked -= rest;
            if (rest > 0) collateral.safeTransfer(k.writer, rest);
            emit Released(id, rest);
            done += 1;
        }
        if (done == 0) revert NothingToSettle();
    }
}
