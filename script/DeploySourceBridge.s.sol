// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {BridgeToken} from "../src/BridgeToken.sol";
import {SourceBridge} from "../src/SourceBridge.sol";

/// @notice Deploys BridgeToken and SourceBridge on the source chain.
contract DeploySourceBridge is Script {
    uint256 public constant DEFAULT_ANVIL_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function run() external returns (BridgeToken sourceToken, SourceBridge sourceBridge) {
        uint256 deployerKey = vm.envOr("DEPLOYER_PRIVATE_KEY", DEFAULT_ANVIL_KEY);
        address owner = vm.addr(deployerKey);

        vm.startBroadcast(deployerKey);
        sourceToken = new BridgeToken("Bridge Token", "BRDG", owner);
        sourceBridge = new SourceBridge(address(sourceToken), owner);
        // Allow owner to mint initial test supply on source chain.
        sourceToken.setMinter(owner, true);
        vm.stopBroadcast();
    }
}
