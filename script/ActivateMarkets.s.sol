// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";

/// @notice Permissionlessly activate any cataloged asset markets in AssetDiscoveryRegistry.
contract ActivateMarkets is Script {
    function run() external {
        address registryAddress = vm.envAddress("ASSET_DISCOVERY_REGISTRY");
        address stockAddress = vm.envAddress("STOCK");

        AssetDiscoveryRegistry registry = AssetDiscoveryRegistry(registryAddress);
        vm.startBroadcast();
        address market = registry.activateMarket(stockAddress);
        vm.stopBroadcast();

        console.log("Activated market:", market);
    }
}
