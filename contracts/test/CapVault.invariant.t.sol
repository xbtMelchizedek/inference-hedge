// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Base} from "./Base.t.sol";
import {CapVault} from "../src/CapVault.sol";
import {CreditSettler} from "../src/CreditSettler.sol";
import {IndexOracle} from "../src/IndexOracle.sol";
import {MockUSD} from "./MockUSD.sol";

contract CapHandler is Test {
    CapVault public vault;
    CreditSettler public settler;
    IndexOracle public oracle;
    MockUSD public usd;
    address public keeper;
    address public operator;
    uint256 public tier;
    uint256 public price = 2e18;
    address[] public actors;

    constructor(CapVault v, CreditSettler s, IndexOracle o, MockUSD u, address k, address op, uint256 t) {
        vault = v;
        settler = s;
        oracle = o;
        usd = u;
        keeper = k;
        operator = op;
        tier = t;
        for (uint256 i; i < 4; i++) {
            address a = address(uint160(0xB000 + i));
            actors.push(a);
            u.mint(a, 1_000_000e18);
            vm.prank(a);
            u.approve(address(v), type(uint256).max);
        }
    }

    function write(uint256 who, uint256 strike, uint256 width, uint256 units, uint8 n, uint256 premium) external {
        strike = bound(strike, 1e17, 5e18);
        width = bound(width, 1e16, 3e18);
        units = bound(units, 1e18, 1_000e18);
        n = uint8(bound(n, 1, 12));
        premium = bound(premium, 0, 100e18);
        vm.prank(actors[who % 4]);
        vault.write(uint64(tier), uint128(strike), uint128(width), uint128(units), uint32(oracle.currentPeriod() + 1), n, uint128(premium));
    }

    function buy(uint256 who, uint256 id, bool credits) external {
        uint256 c = vault.capCount();
        if (c == 0) return;
        vm.prank(actors[who % 4]);
        try vault.buy(id % c, credits ? CreditSettler.Mode.Credits : CreditSettler.Mode.Cash) {} catch {}
    }

    function cancel(uint256 id) external {
        uint256 c = vault.capCount();
        if (c == 0) return;
        CapVault.Cap memory k = vault.caps(id % c);
        vm.prank(k.writer);
        try vault.cancel(id % c) {} catch {}
    }

    function prints(uint256 seed, uint8 n) external {
        n = uint8(bound(n, 1, 40));
        for (uint256 i; i < n; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i))) % 4001;
            uint256 np = price * (8000 + r) / 10_000;
            if (np < 1e15) np = 1e15;
            vm.warp(block.timestamp + 1 hours + (r % 7200));
            (, uint64 ts, bool frozen,,,) = oracle.tiers(tier);
            if (frozen || block.timestamp <= ts) continue;
            vm.prank(keeper);
            oracle.push(tier, np, block.timestamp, 0);
            price = np;
        }
    }

    function jump(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 1 days, 45 days));
    }

    function settle(uint256 id) external {
        uint256 c = vault.capCount();
        if (c == 0) return;
        try vault.settle(id % c) {} catch {}
    }

    function redeem(uint256 who, uint256 units) external {
        address a = actors[who % 4];
        (uint256 u,,) = settler.accounts(a);
        if (u == 0) return;
        vm.prank(operator);
        settler.redeem(a, bound(units, 1, u), 0);
    }
}

contract CapVaultInvariant is Base {
    CapHandler internal h;

    function setUp() public override {
        super.setUp();
        h = new CapHandler(vault, settler, oracle, usd, keeper, operator, TIER);
        targetContract(address(h));
    }

    /// Cap payout never exceeds the writer's collateral, per cap.
    function invariant_paidNeverExceedsCollateral() public view {
        uint256 n = vault.capCount();
        uint256 locked;
        for (uint256 i; i < n; i++) {
            CapVault.Cap memory k = vault.caps(i);
            assertLe(k.paid, k.collateral);
            if (!k.closed) locked += k.collateral - k.paid;
        }
        assertEq(locked, vault.totalLocked());
    }

    /// Vault and settler hold exactly what their books say.
    function invariant_booksBalance() public view {
        assertEq(usd.balanceOf(address(vault)), vault.totalLocked());
        assertEq(usd.balanceOf(address(settler)), settler.totalBacking());
    }
}
