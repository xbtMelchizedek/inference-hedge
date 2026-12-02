// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Base} from "./Base.t.sol";
import {TixPerp} from "../src/TixPerp.sol";
import {IndexOracle} from "../src/IndexOracle.sol";
import {MockUSD} from "./MockUSD.sol";

contract PerpHandler is Test {
    TixPerp public perp;
    IndexOracle public oracle;
    MockUSD public usd;
    address public keeper;
    address[] public actors;
    uint256 public price = 2e18;
    uint256 public lastTs;
    uint256 public tier;

    constructor(TixPerp p, IndexOracle o, MockUSD u, address k, uint256 t) {
        perp = p;
        oracle = o;
        usd = u;
        keeper = k;
        tier = t;
        for (uint256 i; i < 4; i++) {
            address a = address(uint160(0xA000 + i));
            actors.push(a);
            u.mint(a, 1_000_000e18);
            vm.prank(a);
            u.approve(address(p), type(uint256).max);
        }
        lastTs = block.timestamp;
    }

    function _print(uint256 moveSeed) internal {
        uint256 r = moveSeed % 4001; // -20%..+20%
        uint256 np = price * (8000 + r) / 10_000;
        if (np < 1e15) np = 1e15;
        vm.warp(block.timestamp + 1 + (moveSeed % 3600));
        vm.prank(keeper);
        oracle.push(tier, np, block.timestamp, 0);
        price = np;
        lastTs = block.timestamp;
    }

    function addMargin(uint256 who, uint256 amt) external {
        amt = bound(amt, 1e18, 10_000e18);
        address a = actors[who % actors.length];
        vm.prank(a);
        perp.addMargin(amt);
    }

    function fundInsurance(uint256 amt) external {
        amt = bound(amt, 1e18, 5_000e18);
        vm.prank(actors[0]);
        perp.depositInsurance(amt);
    }

    function setClass(uint256 who, bool hedger) external {
        address a = actors[who % actors.length];
        vm.prank(a);
        try perp.setClass(hedger ? TixPerp.Class.Hedger : TixPerp.Class.Speculator) {} catch {}
    }

    function trade(uint256 who, int256 sizeDelta, uint256 withdraw, uint256 moveSeed) external {
        address a = actors[who % actors.length];
        sizeDelta = bound(sizeDelta, -5_000e18, 5_000e18);
        (, uint256 m,,,) = perp.positions(a);
        withdraw = m == 0 ? 0 : bound(withdraw, 0, m);
        if (sizeDelta == 0 && withdraw == 0) return;
        vm.prank(a);
        perp.requestTrade(sizeDelta, withdraw);
        _print(moveSeed);
        try perp.executeTrade(a) {} catch {}
    }

    function move(uint256 moveSeed) external {
        _print(moveSeed);
    }

    function liquidate(uint256 who) external {
        try perp.liquidate(actors[who % actors.length]) {} catch {}
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }
}

contract TixPerpInvariant is Base {
    PerpHandler internal h;

    function setUp() public override {
        super.setUp();
        _push(2e18);
        h = new PerpHandler(perp, oracle, usd, keeper, TIER);
        targetContract(address(h));
    }

    /// Solvency: the contract holds exactly what its books say (no value created or lost).
    function invariant_balanceEqualsBooks() public view {
        assertEq(usd.balanceOf(address(perp)), perp.totalMargin() + perp.insuranceFund());
    }

    function invariant_marginSumAndOI() public view {
        uint256 m;
        uint256 lo;
        uint256 so;
        for (uint256 i; i < h.actorCount(); i++) {
            (int256 s, uint256 mg,,,) = perp.positions(h.actors(i));
            m += mg;
            if (s > 0) lo += uint256(s);
            else so += uint256(-s);
        }
        assertEq(m, perp.totalMargin());
        assertEq(lo, perp.longOI());
        assertEq(so, perp.shortOI());
    }

    /// Leverage: every open position respects its class cap at its last mark price.
    function invariant_leverageAtEntry() public view {
        for (uint256 i; i < h.actorCount(); i++) {
            (int256 s, uint256 mg, uint256 entry,, TixPerp.Class c) = perp.positions(h.actors(i));
            if (s == 0) continue;
            assertLe(perp.notional(s, entry), mg * perp.maxLeverage(c));
        }
    }
}
