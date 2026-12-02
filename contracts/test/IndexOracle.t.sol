// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Base} from "./Base.t.sol";
import {IndexOracle} from "../src/IndexOracle.sol";

contract IndexOracleTest is Base {
    function test_firstPrintAccepted() public {
        _push(2e18);
        assertEq(oracle.priceFresh(TIER), 2e18);
    }

    function test_onlyKeeper() public {
        vm.expectRevert(IndexOracle.NotAuthorized.selector);
        oracle.push(TIER, 1e18, block.timestamp, 0);
    }

    function test_rejectsZeroFutureAndOldPrints() public {
        _push(1e18);
        vm.startPrank(keeper);
        vm.expectRevert(IndexOracle.BadPrint.selector);
        oracle.push(TIER, 0, block.timestamp + 1, 0);
        vm.expectRevert(IndexOracle.BadPrint.selector);
        oracle.push(TIER, 1e18, block.timestamp + 10, 0);
        vm.expectRevert(IndexOracle.BadPrint.selector);
        oracle.push(TIER, 1e18, lastTs, 0);
        vm.stopPrank();
    }

    function test_bigMoveFreezesUntilGuardian() public {
        _push(1e18);
        _push(1.3e18); // +30% > 25%
        (, , bool frozen, , , ) = oracle.tiers(TIER);
        assertTrue(frozen);
        vm.expectRevert(IndexOracle.Frozen.selector);
        oracle.priceFresh(TIER);
        vm.prank(keeper);
        vm.expectRevert(IndexOracle.Frozen.selector);
        oracle.push(TIER, 1e18, block.timestamp + 1, 0);
        vm.prank(guardian);
        oracle.approve(TIER);
        assertEq(oracle.priceFresh(TIER), 1.3e18);
    }

    function test_guardianRejects() public {
        _push(1e18);
        _push(0.5e18);
        vm.prank(guardian);
        oracle.reject(TIER);
        assertEq(oracle.priceFresh(TIER), 1e18);
    }

    function test_finalizeAfterWindowOnly() public {
        _push(1e18);
        _push(2e18);
        vm.expectRevert(IndexOracle.WindowOpen.selector);
        oracle.finalize(TIER);
        vm.warp(block.timestamp + 24 hours);
        oracle.finalize(TIER);
        (uint128 p, , , , , ) = oracle.tiers(TIER);
        assertEq(p, 2e18);
    }

    function test_staleAfterMaxAge() public {
        _push(1e18);
        vm.warp(block.timestamp + 2 hours + 1);
        vm.expectRevert(IndexOracle.Stale.selector);
        oracle.priceFresh(TIER);
    }

    function test_periodAverage() public {
        for (uint256 i; i < 4; i++) {
            vm.warp(block.timestamp + 1 hours);
            _push(1e18 + i * 0.1e18);
        }
        vm.expectRevert(IndexOracle.PeriodOpen.selector);
        oracle.periodAverage(TIER, 0, 1);
        vm.warp(oracle.periodEnd(0));
        assertEq(oracle.periodAverage(TIER, 0, 4), 1.15e18);
        vm.expectRevert(IndexOracle.TooFewPrints.selector);
        oracle.periodAverage(TIER, 0, 5);
    }

    /// A pending print resolved after its period closed must not rewrite that period.
    function test_lateResolvedPrintNotCounted() public {
        _push(1e18);
        vm.warp(oracle.periodEnd(0) - 10);
        _push(2e18); // pending, ts in period 0
        vm.warp(oracle.periodEnd(0) + 1 days);
        vm.prank(guardian);
        oracle.approve(TIER);
        assertEq(oracle.periodAverage(TIER, 0, 1), 1e18);
        assertEq(oracle.periodCount(TIER, 1), 0);
    }

    function testFuzz_averageIsMeanOfSmallSteps(uint256 seed) public {
        uint256 p = 1e18;
        uint256 sum;
        uint256 n = 1 + (seed % 20);
        for (uint256 i; i < n; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i))) % 4001; // +-20%
            p = p * (8000 + r) / 10_000;
            vm.warp(block.timestamp + 1 hours);
            _push(p);
            sum += p;
        }
        vm.warp(oracle.periodEnd(0));
        assertEq(oracle.periodAverage(TIER, 0, n), sum / n);
    }
}
