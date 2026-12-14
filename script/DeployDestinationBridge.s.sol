// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {BridgeToken} from "../src/BridgeToken.sol";
import {DestinationBridge} from "../src/DestinationBridge.sol";

/// @notice Deploys BridgeToken and DestinationBridge on the destination chain and grants mint permission.
contract DeployDestinationBridge is Script {
    uint256 public constant DEFAULT_ANVIL_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    function deployWithConfig(
        address relayerAddress,
        uint256 trustedSourceChainId,
        address trustedSourceBridge,
        uint256 deployerKey
    ) public returns (BridgeToken destToken, DestinationBridge destBridge) {
        address owner = vm.addr(deployerKey);

        vm.startBroadcast(deployerKey);
        destToken = new BridgeToken("Bridge Token", "BRDG", owner);
        destBridge =
            new DestinationBridge(address(destToken), relayerAddress, trustedSourceChainId, trustedSourceBridge, owner);
        // Grant DestinationBridge permission to mint bridged tokens.
        destToken.setMinter(address(destBridge), true);
        vm.stopBroadcast();
    }

    function run() external returns (BridgeToken destToken, DestinationBridge destBridge) {
        uint256 deployerKey = vm.envOr("DEPLOYER_PRIVATE_KEY", DEFAULT_ANVIL_KEY);
        address relayerAddress = vm.envAddress("RELAYER_ADDRESS");
        uint256 trustedSourceChainId = vm.envUint("SOURCE_CHAIN_ID");
        address trustedSourceBridge = vm.envAddress("SOURCE_BRIDGE_ADDRESS");

        return deployWithConfig(relayerAddress, trustedSourceChainId, trustedSourceBridge, deployerKey);
    }
}
