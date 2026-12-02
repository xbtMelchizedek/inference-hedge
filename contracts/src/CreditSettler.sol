// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20, SafeTransfer} from "./IERC20.sol";

/// @title CreditSettler
/// @notice Pays a cap payout either in cash (the collateral token) or as inference credits
///         booked at the settlement index price. Credits are a non-transferable ledger entry,
///         not a token. An operator redeems credits when it delivers inference off-chain
///         (citing a FLOP receipt root) and receives the cash backing them. Unredeemed credits
///         can be cashed out by their holder after CREDIT_EXPIRY, so nothing is ever stuck.
///         Invariant: for every settlement, value(credits) + cash dust == payout, exactly.
/// @dev TESTNET PROTOTYPE. Unaudited. FLOP testnet inference settles at a fixed network price,
///      so credit pricing on testnet does not reflect a live market.
contract CreditSettler {
    using SafeTransfer for IERC20;

    uint256 internal constant WAD = 1e18;
    uint256 public constant CREDIT_EXPIRY = 30 days;

    enum Mode {
        Cash,
        Credits
    }

    struct Account {
        uint256 units; // IU credits, 1e18
        uint256 backing; // collateral held for those credits
        uint64 lastCredit; // time of last credit booking
    }

    IERC20 public immutable collateral;
    address public owner;
    address public vault; // the only caller allowed to settle
    address public operator; // redeems credits on delivery

    mapping(address => Account) public accounts;
    uint256 public totalBacking;

    event Settled(address indexed to, uint256 amount, Mode mode, uint256 units, uint256 price, uint256 dust);
    event Redeemed(address indexed account, uint256 units, uint256 cash, bytes32 receiptRoot);
    event CashedOut(address indexed account, uint256 units, uint256 cash);

    error NotAuthorized();
    error BadArgs();
    error NotExpired();

    constructor(IERC20 collateral_) {
        collateral = collateral_;
        owner = msg.sender;
    }

    function setVault(address v) external {
        if (msg.sender != owner || vault != address(0) || v == address(0)) revert NotAuthorized();
        vault = v;
    }

    function setOperator(address o) external {
        if (msg.sender != owner || o == address(0)) revert NotAuthorized();
        operator = o;
    }

    /// @notice Called by the vault after approving `amount`. Pulls the payout and routes it.
    function settle(address to, uint256 amount, Mode mode, uint256 price) external returns (uint256 units) {
        if (msg.sender != vault) revert NotAuthorized();
        if (to == address(0) || price == 0) revert BadArgs();
        if (amount == 0) return 0;
        collateral.safeTransferFrom(msg.sender, address(this), amount);
        uint256 dust;
        if (mode == Mode.Cash) {
            dust = amount;
        } else {
            units = amount * WAD / price;
            uint256 backing = units * price / WAD;
            dust = amount - backing;
            Account storage a = accounts[to];
            a.units += units;
            a.backing += backing;
            a.lastCredit = uint64(block.timestamp);
            totalBacking += backing;
        }
        if (dust > 0) collateral.safeTransfer(to, dust);
        emit Settled(to, amount, mode, units, price, dust);
    }

    /// @notice Operator delivered `units` of inference to `account` off-chain; take the backing.
    function redeem(address account, uint256 units, bytes32 receiptRoot) external {
        if (msg.sender != operator) revert NotAuthorized();
        uint256 cash = _burn(account, units);
        collateral.safeTransfer(msg.sender, cash);
        emit Redeemed(account, units, cash, receiptRoot);
    }

    /// @notice Holder takes cash for unredeemed credits after expiry.
    function cashOut(uint256 units) external {
        Account storage a = accounts[msg.sender];
        if (block.timestamp < uint256(a.lastCredit) + CREDIT_EXPIRY) revert NotExpired();
        uint256 cash = _burn(msg.sender, units);
        collateral.safeTransfer(msg.sender, cash);
        emit CashedOut(msg.sender, units, cash);
    }

    function _burn(address account, uint256 units) internal returns (uint256 cash) {
        Account storage a = accounts[account];
        if (units == 0 || units > a.units) revert BadArgs();
        cash = units == a.units ? a.backing : a.backing * units / a.units;
        a.units -= units;
        a.backing -= cash;
        totalBacking -= cash;
    }
}
