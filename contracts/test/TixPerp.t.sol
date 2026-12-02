// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {TixPerp} from "../src/TixPerp.sol";

contract TixPerpTest is Base {
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal lp = makeAddr("lp");

    function setUp() public override {
        super.setUp();
        _fund(alice, 1_000e18);
        _fund(bob, 1_000e18);
        _fund(lp, 10_000e18);
        vm.prank(lp);
        perp.depositInsurance(5_000e18);
        _push(2e18);
    }

    function _bal() internal view returns (bool) {
        return usd.balanceOf(address(perp)) == perp.totalMargin() + perp.insuranceFund();
    }

    function test_executeNeedsNewerPrint() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        vm.prank(alice);
        perp.requestTrade(10e18, 0);
        vm.expectRevert(TixPerp.TooEarly.selector);
        perp.executeTrade(alice); // last print is older than the request
        vm.warp(block.timestamp + 60);
        _push(2e18);
        perp.executeTrade(alice);
        (int256 s,,,,) = perp.positions(alice);
        assertEq(s, 10e18);
    }

    function test_speculatorMax2x() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        // 2x of 100 at $2 = 100 units
        _trade(alice, 100e18, 0, 2e18);
        vm.prank(alice);
        perp.requestTrade(1e18, 0);
        vm.warp(block.timestamp + 60);
        _push(2e18);
        vm.expectRevert(TixPerp.Leverage.selector);
        perp.executeTrade(alice);
    }

    function test_hedgerMax1x() public {
        vm.startPrank(alice);
        perp.setClass(TixPerp.Class.Hedger);
        perp.addMargin(100e18);
        perp.requestTrade(51e18, 0); // 102 notional > 100 margin
        vm.stopPrank();
        vm.warp(block.timestamp + 60);
        _push(2e18);
        vm.expectRevert(TixPerp.Leverage.selector);
        perp.executeTrade(alice);
        _trade(alice, 50e18, 0, 2e18);
        assertTrue(_bal());
    }

    function test_classLockedWhileOpen() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        _trade(alice, 10e18, 0, 2e18);
        vm.prank(alice);
        vm.expectRevert(TixPerp.ClassLocked.selector);
        perp.setClass(TixPerp.Class.Hedger);
    }

    function test_longGainPaidFromFundAndWithdrawn() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        _trade(alice, 50e18, 0, 2e18); // 100 notional, 1x
        uint256 fundBefore = perp.insuranceFund();
        _trade(alice, -50e18, 0, 2.2e18); // close at +10% -> +10 gain (minus tiny funding)
        (, uint256 m,,,) = perp.positions(alice);
        assertApproxEqAbs(m, 110e18, 0.01e18);
        assertApproxEqAbs(perp.insuranceFund(), fundBefore - 10e18, 0.01e18);
        _trade(alice, 0, m, 2.2e18);
        assertApproxEqAbs(usd.balanceOf(alice), 1_010e18, 0.01e18);
        assertTrue(_bal());
    }

    function test_gainsCappedByFund() public {
        // fresh perp with a tiny fund
        TixPerp p2 = new TixPerp(perp.collateral(), oracle, TIER);
        vm.startPrank(alice);
        usd.approve(address(p2), type(uint256).max);
        p2.depositInsurance(1e18);
        p2.addMargin(100e18);
        p2.requestTrade(100e18, 0);
        vm.stopPrank();
        vm.warp(block.timestamp + 60);
        _push(2e18);
        p2.executeTrade(alice);
        vm.prank(alice);
        p2.requestTrade(-100e18, 0);
        vm.warp(block.timestamp + 60);
        _push(2.4e18); // +40 owed, only 1 in fund
        p2.executeTrade(alice);
        assertEq(p2.insuranceFund(), 0);
        assertGt(p2.unpaidGains(), 38e18);
        assertEq(usd.balanceOf(address(p2)), p2.totalMargin() + p2.insuranceFund());
    }

    function test_liquidation() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        _trade(alice, 100e18, 0, 2e18); // 200 notional, 2x
        vm.expectRevert(TixPerp.NotLiquidatable.selector);
        perp.liquidate(alice);
        vm.warp(block.timestamp + 60);
        _push(1.6e18); // loss 40, equity 60: healthy
        vm.expectRevert(TixPerp.NotLiquidatable.selector);
        perp.liquidate(alice);
        vm.warp(block.timestamp + 60);
        _push(1.28e18);
        vm.warp(block.timestamp + 60);
        _push(1.1e18); // loss 90, equity ~10 < 16.67% of 110 = 18.3
        uint256 fundBefore = perp.insuranceFund();
        vm.prank(bob);
        perp.liquidate(alice);
        (int256 s, uint256 m,,,) = perp.positions(alice);
        assertEq(s, 0);
        assertEq(m, 0);
        assertEq(usd.balanceOf(bob), 1_000e18 + 1.1e18); // 1% of 110 notional
        assertEq(perp.insuranceFund(), fundBefore + 100e18 - 1.1e18);
        assertEq(perp.longOI(), 0);
        assertTrue(_bal());
    }

    function test_underwaterCannotTradeOnlyLiquidate() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        _trade(alice, 100e18, 0, 2e18);
        // two steps of -20% -> 1.28: loss 72, equity 28 > maint? 16.67% of 128 = 21.3 -> healthy
        vm.warp(block.timestamp + 60);
        _push(1.6e18);
        vm.warp(block.timestamp + 60);
        _push(1.28e18);
        vm.warp(block.timestamp + 60);
        _push(1.0e18); // loss 100 -> equity 0
        vm.prank(alice);
        perp.requestTrade(-1e18, 0);
        vm.warp(block.timestamp + 60);
        _push(0.9e18);
        vm.expectRevert(TixPerp.Underwater.selector);
        perp.executeTrade(alice);
        perp.liquidate(alice);
        assertTrue(_bal());
    }

    function test_fundingLongsPayWhenLongSkewed() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        _trade(alice, 40e18, 0, 2e18);
        vm.warp(block.timestamp + 1 hours);
        _push(2e18);
        perp.accrue();
        // 100% long skew -> 0.1%/h of price 2 per unit -> 0.002 per unit-hour
        assertApproxEqAbs(perp.cumFunding(), 0.002e18, 0.0001e18);
        int256 eq = perp.equityAt(alice, 2e18);
        assertLt(eq, 100e18);
    }

    function test_frozenOracleBlocksTradesAndLiquidations() public {
        vm.prank(alice);
        perp.addMargin(100e18);
        _trade(alice, 10e18, 0, 2e18);
        vm.warp(block.timestamp + 60);
        _push(3e18); // +50% -> pending, frozen
        vm.prank(alice);
        perp.requestTrade(-10e18, 0);
        vm.warp(block.timestamp + 60);
        vm.expectRevert();
        perp.executeTrade(alice);
        vm.expectRevert();
        perp.liquidate(alice);
    }
}
