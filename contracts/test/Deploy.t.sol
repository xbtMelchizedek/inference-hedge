// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Deploy} from "../script/Deploy.s.sol";

contract DeployTest is Test {
    function test_refusesOtherChains() public {
        Deploy d = new Deploy();
        vm.chainId(1);
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, 1));
        d.run();
        vm.chainId(999); // HyperEVM mainnet
        vm.expectRevert(abi.encodeWithSelector(Deploy.WrongChain.selector, 999));
        d.run();
    }

    function test_anvilDeployWires() public {
        Deploy d = new Deploy();
        vm.chainId(31337);
        d.run();
    }
}
