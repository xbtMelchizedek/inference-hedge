// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "../src/IERC20.sol";
import {IndexOracle} from "../src/IndexOracle.sol";
import {TixPerp} from "../src/TixPerp.sol";
import {CapVault} from "../src/CapVault.sol";
import {CreditSettler} from "../src/CreditSettler.sol";
import {MockUSD} from "./MockUSD.sol";

abstract contract Base is Test {
    uint256 internal constant WAD = 1e18;
    uint256 internal constant TIER = 150;
    uint256 internal constant PERIOD = 30 days;

    MockUSD internal usd;
    IndexOracle internal oracle;
    TixPerp internal perp;
    CreditSettler internal settler;
    CapVault internal vault;

    address internal keeper = makeAddr("keeper");
    address internal guardian = makeAddr("guardian");
    address internal operator = makeAddr("operator");
    uint256 internal lastTs;

    function setUp() public virtual {
        vm.warp(1_800_000_000);
        usd = new MockUSD();
        oracle = new IndexOracle(keeper, guardian, block.timestamp, PERIOD);
        perp = new TixPerp(IERC20(address(usd)), oracle, TIER);
        settler = new CreditSettler(IERC20(address(usd)));
        vault = new CapVault(IERC20(address(usd)), oracle, settler);
        settler.setVault(address(vault));
        settler.setOperator(operator);
    }

    function _fund(address who, uint256 amt) internal {
        usd.mint(who, amt);
        vm.startPrank(who);
        usd.approve(address(perp), type(uint256).max);
        usd.approve(address(vault), type(uint256).max);
        vm.stopPrank();
    }

    /// push a print at the current block time (advancing 1s if needed)
    function _push(uint256 price) internal {
        if (block.timestamp <= lastTs) vm.warp(lastTs + 1);
        vm.prank(keeper);
        oracle.push(TIER, price, block.timestamp, bytes32(0));
        lastTs = block.timestamp;
    }

    function _trade(address who, int256 sizeDelta, uint256 withdraw, uint256 nextPrice) internal {
        vm.prank(who);
        perp.requestTrade(sizeDelta, withdraw);
        vm.warp(block.timestamp + 60);
        _push(nextPrice);
        perp.executeTrade(who);
    }
}
