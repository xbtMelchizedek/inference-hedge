// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @title IndexOracle
/// @notice Keeper-pushed prints of a capability-tier inference index (USD per IU, 1e18 = $1).
///         A print that moves more than MAX_STEP_BPS from the last accepted print is held as
///         pending and freezes the tier until a guardian approves or rejects it, or until the
///         dispute window passes. Per-period averages feed CapVault settlement.
/// @dev TESTNET PROTOTYPE. Unaudited. On FLOP testnet inference settles at one fixed network
///      price (Flop Labs, Dec 2 2026), so prints come from simulated or outside public feeds.
contract IndexOracle {
    struct Tier {
        uint128 price; // last accepted print
        uint64 ts; // timestamp of last accepted print
        bool frozen; // a pending print awaits approval / rejection / window
        uint128 pendingPrice;
        uint64 pendingTs;
        uint64 pendingAt; // block time the pending print arrived
    }

    uint256 public constant MAX_STEP_BPS = 2500; // 25% per print
    uint256 public constant DISPUTE_WINDOW = 24 hours;
    uint256 public constant MAX_AGE = 2 hours;

    uint256 public immutable genesis;
    uint256 public immutable periodLength;

    address public owner;
    address public pendingOwner;
    address public keeper;
    address public guardian;

    mapping(uint256 => Tier) public tiers;
    mapping(uint256 => mapping(uint256 => uint256)) public periodSum;
    mapping(uint256 => mapping(uint256 => uint256)) public periodCount;

    event Print(uint256 indexed tierId, uint256 price, uint256 ts, bytes32 inputsRoot, uint256 period, bool counted);
    event Pending(uint256 indexed tierId, uint256 price, uint256 ts, bytes32 inputsRoot);
    event Rejected(uint256 indexed tierId, uint256 price, uint256 ts);
    event RoleSet(bytes32 indexed role, address who);

    error NotAuthorized();
    error BadPrint();
    error Frozen();
    error Stale();
    error NotFrozen();
    error WindowOpen();
    error PeriodOpen();
    error TooFewPrints();

    constructor(address keeper_, address guardian_, uint256 genesis_, uint256 periodLength_) {
        require(keeper_ != address(0) && guardian_ != address(0) && periodLength_ >= 1 hours, "args");
        owner = msg.sender;
        keeper = keeper_;
        guardian = guardian_;
        genesis = genesis_;
        periodLength = periodLength_;
    }

    // ---------------------------------------------------------------- admin
    function setKeeper(address k) external {
        if (msg.sender != owner) revert NotAuthorized();
        require(k != address(0), "zero");
        keeper = k;
        emit RoleSet("keeper", k);
    }

    function setGuardian(address g) external {
        if (msg.sender != owner) revert NotAuthorized();
        require(g != address(0), "zero");
        guardian = g;
        emit RoleSet("guardian", g);
    }

    function transferOwnership(address o) external {
        if (msg.sender != owner) revert NotAuthorized();
        pendingOwner = o;
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NotAuthorized();
        owner = pendingOwner;
        pendingOwner = address(0);
        emit RoleSet("owner", owner);
    }

    // ---------------------------------------------------------------- prints
    function push(uint256 tierId, uint256 price, uint256 ts, bytes32 inputsRoot) external {
        if (msg.sender != keeper) revert NotAuthorized();
        Tier storage t = tiers[tierId];
        if (t.frozen) revert Frozen();
        if (price == 0 || price > type(uint128).max || ts > block.timestamp || ts <= t.ts || ts < genesis) {
            revert BadPrint();
        }
        if (t.price != 0) {
            uint256 last = t.price;
            uint256 diff = price > last ? price - last : last - price;
            if (diff * 10_000 > last * MAX_STEP_BPS) {
                t.frozen = true;
                t.pendingPrice = uint128(price);
                t.pendingTs = uint64(ts);
                t.pendingAt = uint64(block.timestamp);
                emit Pending(tierId, price, ts, inputsRoot);
                return;
            }
        }
        _accept(tierId, t, price, ts, inputsRoot);
    }

    /// @notice Human approval point: guardian accepts a pending print before the window ends.
    function approve(uint256 tierId) external {
        if (msg.sender != guardian) revert NotAuthorized();
        Tier storage t = tiers[tierId];
        if (!t.frozen) revert NotFrozen();
        _resolve(tierId, t);
    }

    /// @notice Human dispute point: guardian rejects a pending print.
    function reject(uint256 tierId) external {
        if (msg.sender != guardian) revert NotAuthorized();
        Tier storage t = tiers[tierId];
        if (!t.frozen) revert NotFrozen();
        emit Rejected(tierId, t.pendingPrice, t.pendingTs);
        t.frozen = false;
        t.pendingPrice = 0;
        t.pendingTs = 0;
        t.pendingAt = 0;
    }

    /// @notice Anyone can accept a pending print once the dispute window has passed undisputed.
    function finalize(uint256 tierId) external {
        Tier storage t = tiers[tierId];
        if (!t.frozen) revert NotFrozen();
        if (block.timestamp < uint256(t.pendingAt) + DISPUTE_WINDOW) revert WindowOpen();
        _resolve(tierId, t);
    }

    function _resolve(uint256 tierId, Tier storage t) private {
        uint256 p = t.pendingPrice;
        uint256 ts = t.pendingTs;
        t.frozen = false;
        t.pendingPrice = 0;
        t.pendingTs = 0;
        t.pendingAt = 0;
        _accept(tierId, t, p, ts, bytes32(0));
    }

    /// @dev Only prints whose timestamp falls in the period that is open at block time count
    ///      toward a period average, so a late or resolved-later print can never rewrite a
    ///      closed period that caps may already have settled on.
    function _accept(uint256 tierId, Tier storage t, uint256 price, uint256 ts, bytes32 root) private {
        t.price = uint128(price);
        t.ts = uint64(ts);
        uint256 p = (ts - genesis) / periodLength;
        bool counted = block.timestamp >= genesis && p == (block.timestamp - genesis) / periodLength;
        if (counted) {
            periodSum[tierId][p] += price;
            periodCount[tierId][p] += 1;
        }
        emit Print(tierId, price, ts, root, p, counted);
    }

    // ---------------------------------------------------------------- reads
    /// @notice Last accepted price; reverts if the tier is frozen, stale or empty.
    function priceFresh(uint256 tierId) external view returns (uint256) {
        Tier storage t = tiers[tierId];
        if (t.frozen) revert Frozen();
        if (t.price == 0 || block.timestamp > uint256(t.ts) + MAX_AGE) revert Stale();
        return t.price;
    }

    /// @notice Last accepted price and its timestamp; reverts if frozen, stale or empty.
    function freshPrint(uint256 tierId) external view returns (uint256 price, uint256 ts) {
        Tier storage t = tiers[tierId];
        if (t.frozen) revert Frozen();
        if (t.price == 0 || block.timestamp > uint256(t.ts) + MAX_AGE) revert Stale();
        return (t.price, t.ts);
    }

    function currentPeriod() public view returns (uint256) {
        return block.timestamp < genesis ? 0 : (block.timestamp - genesis) / periodLength;
    }

    function periodEnd(uint256 period) public view returns (uint256) {
        return genesis + (period + 1) * periodLength;
    }

    /// @notice Average of counted prints in a closed period.
    function periodAverage(uint256 tierId, uint256 period, uint256 minPrints) external view returns (uint256) {
        if (block.timestamp < periodEnd(period)) revert PeriodOpen();
        uint256 n = periodCount[tierId][period];
        if (n == 0 || n < minPrints) revert TooFewPrints();
        return periodSum[tierId][period] / n;
    }
}
