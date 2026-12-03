// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {MockStockToken} from "../src/MockStockToken.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {StonkLend} from "../src/StonkLend.sol";

/// @notice Execute delayed approvals, activate markets, and seed demo balances.
/// Run after the governance delay from Deploy.s.sol has expired:
///   forge script script/ActivateMarkets.s.sol --rpc-url $RPC_URL \
///     --private-key $PRIVATE_KEY --broadcast
contract ActivateMarkets is Script {
    function run() external {
        address registryAddress = vm.envAddress("ASSET_DISCOVERY_REGISTRY");
        address stockAddress = vm.envAddress("STOCK");
        address secondStockAddress = vm.envAddress("SECOND_STOCK");
        address lendAddress = vm.envAddress("STONK_LEND");
        address secondLendAddress = vm.envAddress("SECOND_STONK_LEND");
        address usdcAddress = vm.envAddress("USDC");

        AssetDiscoveryRegistry registry = AssetDiscoveryRegistry(registryAddress);
        vm.startBroadcast();
        registry.executeAssetApproval(stockAddress);
        registry.executeAssetApproval(secondStockAddress);
        registry.activateMarket(stockAddress, lendAddress);
        registry.activateMarket(secondStockAddress, secondLendAddress);

        MockUSDC usdc = MockUSDC(usdcAddress);
        usdc.mint(msg.sender, 200_000e6);
        usdc.approve(lendAddress, 100_000e6);
        StonkLend(lendAddress).fundMarket(100_000e6);
        usdc.approve(secondLendAddress, 100_000e6);
        StonkLend(secondLendAddress).fundMarket(100_000e6);
        MockStockToken(stockAddress).mint(msg.sender, 10_000 ether);
        MockStockToken(secondStockAddress).mint(msg.sender, 10_000 ether);
        vm.stopBroadcast();

        console.log("Markets activated and demo balances seeded.");
    }
}
