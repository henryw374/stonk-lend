// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {StonkLend} from "../src/StonkLend.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {MockStockToken} from "../src/MockStockToken.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";

/// @notice Base Sepolia deploy (chain id 84532). Run:
///   export SEPOLIA_RPC_URL=... PRIVATE_KEY=...
///   forge script script/Deploy.s.sol --rpc-url $SEPOLIA_RPC_URL \
///     --private-key $PRIVATE_KEY --broadcast --verify \
///     --etherscan-api-key $BASESCAN_API_KEY
/// Deploys the mocks + StonkLend, funds the pool with 100,000 mock USDC and
/// mints 10,000 mock mAAPL to the deployer for demoing. The deployer owns
/// the mocks, so it can also run script/Stress.s.sol afterwards.
/// Never use a mainnet key or real funds with this script.
contract Deploy is Script {
    function run() external {
        vm.startBroadcast();
        MockPriceFeed feed = new MockPriceFeed(250e8); // mAAPL starts at $250
        MockStockToken stock = new MockStockToken();
        MockUSDC usdc = new MockUSDC();
        StonkLend lend = new StonkLend(address(stock), address(usdc), address(feed));
        AssetDiscoveryRegistry registry = new AssetDiscoveryRegistry(2 days);
        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        registry.recordDiscovery(
            discoveryId,
            address(stock),
            "mAAPL",
            "Mock Tokenized AAPL",
            "testnet://mock-mAAPL"
        );
        registry.approveAsset(address(stock), address(feed));
        registry.activateMarket(address(stock), address(lend));

        usdc.mint(msg.sender, 100_000e6);
        usdc.approve(address(lend), 100_000e6);
        lend.fundMarket(100_000e6);
        stock.mint(msg.sender, 10_000 ether);
        vm.stopBroadcast();

        console.log("MockPriceFeed (mAAPL $250):", address(feed));
        console.log("MockStockToken (mAAPL):", address(stock));
        console.log("MockUSDC:", address(usdc));
        console.log("StonkLend:", address(lend));
        console.log("AssetDiscoveryRegistry:", address(registry));
        console.log("Deployer (owns the mocks):", msg.sender);
    }
}
