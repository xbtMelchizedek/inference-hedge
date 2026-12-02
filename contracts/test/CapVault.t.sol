// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {CapVault} from "../src/CapVault.sol";
import {CreditSettler} from "../src/CreditSettler.sol";

contract CapVaultTest is Base {
    address internal writer = makeAddr("writer");
    address internal buyer = makeAddr("buyer");

    function setUp() public override {
        super.setUp();
        _fund(writer, 10_000e18);
        _fund(buyer, 10_000e18);
    }

    /// strike $2, width $1, 100 IU per period, 3 periods starting next period, premium 20
    function _write() internal returns (uint256 id) {
        vm.prank(writer);
        id = vault.write(uint64(TIER), 2e18, 1e18, 100e18, 1, 3, 20e18);
    }

    function _fillPeriod(uint256 period, uint256 price) internal {
        uint256 start = oracle.periodEnd(period) - PERIOD;
        if (block.timestamp < start) vm.warp(start);
        for (uint256 i; i < 12; i++) {
            vm.warp(block.timestamp + 1 hours);
            _push(price);
        }
    }

    function test_writeLocksMaxPayout() public {
        uint256 id = _write();
        assertEq(vault.caps(id).collateral, 300e18);
        assertEq(usd.balanceOf(address(vault)), 300e18);
        assertEq(vault.totalLocked(), 300e18);
    }

    function test_cannotWriteOrBuyStartedPeriod() public {
        vm.prank(writer);
        vm.expectRevert(CapVault.Started.selector);
        vault.write(uint64(TIER), 2e18, 1e18, 1e18, 0, 1, 0);
        uint256 id = _write();
        vm.warp(oracle.periodEnd(0));
        vm.prank(buyer);
        vm.expectRevert(CapVault.Started.selector);
        vault.buy(id, CreditSettler.Mode.Cash);
    }

    function test_buyPaysPremiumToWriter() public {
        uint256 id = _write();
        vm.prank(buyer);
        vault.buy(id, CreditSettler.Mode.Cash);
        assertEq(usd.balanceOf(writer), 10_000e18 - 300e18 + 20e18);
    }

    function test_cancelUnsold() public {
        uint256 id = _write();
        vm.prank(writer);
        vault.cancel(id);
        assertEq(usd.balanceOf(writer), 10_000e18);
        assertEq(vault.totalLocked(), 0);
    }

    function test_settleCashInOutAndCapped() public {
        uint256 id = _write();
        vm.prank(buyer);
        vault.buy(id, CreditSettler.Mode.Cash);
        _push(2e18);
        _fillPeriod(1, 2.5e18); // in the money: 0.5 * 100 = 50
        // period 2: two steps up to 3.6 (> strike+width) -> capped at 100
        uint256 s2 = oracle.periodEnd(2) - PERIOD;
        vm.warp(s2);
        _push(3e18);
        _fillPeriod(2, 3.6e18);
        _fillPeriod(3, 1.5e18 * 2); // 3.0 -> capped 100? (3.0-2.0=1.0 = width) -> 100
        vm.warp(oracle.periodEnd(3));
        uint256 before = usd.balanceOf(buyer);
        vault.settle(id);
        uint256 got = usd.balanceOf(buyer) - before;
        CapVault.Cap memory k = vault.caps(id);
        assertTrue(k.closed);
        assertEq(k.paid, got);
        assertLe(k.paid, k.collateral);
        assertEq(usd.balanceOf(address(vault)), 0);
        assertGt(got, 50e18);
    }

    function test_settleOutOfMoneyReleasesAll() public {
        uint256 id = _write();
        vm.prank(buyer);
        vault.buy(id, CreditSettler.Mode.Cash);
        _push(1.5e18);
        for (uint256 p = 1; p <= 3; p++) {
            _fillPeriod(p, 1.5e18);
        }
        vm.warp(oracle.periodEnd(3));
        uint256 wb = usd.balanceOf(writer);
        vault.settle(id);
        assertEq(usd.balanceOf(writer) - wb, 300e18);
    }

    function test_voidPeriodAfterGrace() public {
        uint256 id = _write();
        vm.prank(buyer);
        vault.buy(id, CreditSettler.Mode.Cash);
        vm.warp(oracle.periodEnd(1));
        vm.expectRevert(CapVault.NothingToSettle.selector);
        vault.settle(id); // no prints, still inside grace
        vm.warp(oracle.periodEnd(3) + 7 days);
        vault.settle(id);
        assertTrue(vault.caps(id).closed);
        assertEq(vault.caps(id).paid, 0);
    }

    function test_creditsModeBooksCreditsAndOperatorRedeems() public {
        uint256 id = _write();
        vm.prank(buyer);
        vault.buy(id, CreditSettler.Mode.Credits);
        _push(2e18);
        _fillPeriod(1, 2.5e18);
        vm.warp(oracle.periodEnd(1));
        vault.settle(id);
        (uint256 units, uint256 backing,) = settler.accounts(buyer);
        assertEq(backing, 50e18);
        assertEq(units, 20e18); // 50 / 2.5
        vm.prank(operator);
        settler.redeem(buyer, 10e18, keccak256("receipt"));
        assertEq(usd.balanceOf(operator), 25e18);
        vm.prank(buyer);
        vm.expectRevert(CreditSettler.NotExpired.selector);
        settler.cashOut(10e18);
        vm.warp(block.timestamp + 30 days);
        vm.prank(buyer);
        settler.cashOut(10e18);
        (units, backing,) = settler.accounts(buyer);
        assertEq(units, 0);
        assertEq(backing, 0);
        assertEq(usd.balanceOf(address(settler)), settler.totalBacking());
    }

    function test_onlyVaultSettles() public {
        vm.expectRevert(CreditSettler.NotAuthorized.selector);
        settler.settle(buyer, 1, CreditSettler.Mode.Cash, 1e18);
    }

    /// value(credits) + dust == payout, for any amount and price.
    function testFuzz_creditValueEqualsPayout(uint96 amount, uint128 price) public {
        vm.assume(amount > 0 && price > 0);
        usd.mint(address(vault), amount);
        vm.startPrank(address(vault));
        usd.approve(address(settler), amount);
        uint256 units = settler.settle(buyer, amount, CreditSettler.Mode.Credits, price);
        vm.stopPrank();
        (, uint256 backing,) = settler.accounts(buyer);
        uint256 dust = usd.balanceOf(buyer) - 10_000e18;
        assertEq(backing + dust, amount);
        assertEq(backing, units * price / 1e18);
        assertEq(usd.balanceOf(address(settler)), backing);
    }

    /// payout per period never exceeds units * width.
    function testFuzz_payoutBounded(uint128 strike, uint128 width, uint128 units, uint128 avg) public view {
        vm.assume(strike > 0 && width > 0 && units > 0);
        CapVault.Cap memory k;
        k.strike = strike;
        k.width = width;
        k.units = units;
        uint256 pay = vault.payoutFor(k, avg);
        assertLe(pay, uint256(units) * width / 1e18);
        if (avg <= strike) assertEq(pay, 0);
    }
}
