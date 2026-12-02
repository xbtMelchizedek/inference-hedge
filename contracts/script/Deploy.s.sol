// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "../src/IERC20.sol";
import {IndexOracle} from "../src/IndexOracle.sol";
import {TixPerp} from "../src/TixPerp.sol";
import {CreditSettler} from "../src/CreditSettler.sol";
import {CapVault} from "../src/CapVault.sol";
import {MockUSD} from "../test/MockUSD.sol";

/// @notice Testnet-only deploy. Refuses every chain except local anvil (31337) and
///         HyperEVM testnet (998). FLOP L1 testnet exposes no general EVM contracts, so it has
///         no chain id here. Creates no token on a public chain: on 998 the collateral must be
///         an existing token passed in COLLATERAL. MockUSD is deployed on anvil only.
contract Deploy is Script {
    error WrongChain(uint256 chainId);

    uint256 internal constant TIER = 150; // tier floor: Epoch-style score >= 150
    uint256 internal constant PERIOD = 30 days;

    function run() external {
        uint256 id = block.chainid;
        if (id != 31337 && id != 998) revert WrongChain(id);
        address deployer = msg.sender;
        vm.startBroadcast();
        address coll;
        if (id == 31337) {
            coll = address(new MockUSD());
        } else {
            coll = vm.envAddress("COLLATERAL");
            require(coll.code.length > 0, "collateral not a contract");
        }
        IndexOracle oracle = new IndexOracle(deployer, deployer, block.timestamp, PERIOD);
        TixPerp perp = new TixPerp(IERC20(coll), oracle, TIER);
        CreditSettler settler = new CreditSettler(IERC20(coll));
        CapVault vault = new CapVault(IERC20(coll), oracle, settler);
        settler.setVault(address(vault));
        settler.setOperator(deployer);
        vm.stopBroadcast();

        require(settler.vault() == address(vault) && address(vault.oracle()) == address(oracle), "wiring");
        require(address(perp.oracle()) == address(oracle) && perp.tierId() == TIER, "wiring");
        console2.log("chainId", id);
        console2.log("collateral", coll);
        console2.log("IndexOracle", address(oracle));
        console2.log("TixPerp", address(perp));
        console2.log("CreditSettler", address(settler));
        console2.log("CapVault", address(vault));
    }
}
