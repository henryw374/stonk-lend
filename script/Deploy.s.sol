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
/// Deploys two isolated mock markets, funds each with 100,000 mock USDC and
/// mints demo collateral for both markets. The deployer owns the mocks, so it
/// can also run script/Stress.s.sol afterwards.
/// Never use a mainnet key or real funds with this script.
contract Deploy is Script {
    function run() external {
        vm.startBroadcast();
        MockPriceFeed feed = new MockPriceFeed(250e8); // mAAPL starts at $250
        MockPriceFeed secondFeed = new MockPriceFeed(100e8); // mTSLA starts at $100
        MockStockToken stock = new MockStockToken();
        MockStockToken secondStock = new MockStockToken();
        MockUSDC usdc = new MockUSDC();
        AssetDiscoveryRegistry registry = new AssetDiscoveryRegistry(2 days, address(usdc));
        StonkLend lend = new StonkLend(address(stock), address(usdc), address(feed), address(registry));
        StonkLend secondLend =
            new StonkLend(address(secondStock), address(usdc), address(secondFeed), address(registry));
        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        registry.recordDiscovery(discoveryId, address(stock), "mAAPL", "Mock Tokenized AAPL", "testnet://mock-mAAPL");
        registry.approveAsset(address(stock), address(feed));
        bytes32 secondDiscoveryId = keccak256("coinbase:mTSLA");
        registry.recordDiscovery(
            secondDiscoveryId, address(secondStock), "mTSLA", "Mock Tokenized TSLA", "testnet://mock-mTSLA"
        );
        registry.approveAsset(address(secondStock), address(secondFeed));
        // The deployment script is a local/testnet bootstrap; advance the
        // simulated clock so the governed approvals can be activated.
        vm.warp(block.timestamp + 2 days);
        registry.executeAssetApproval(address(stock));
        registry.executeAssetApproval(address(secondStock));
        registry.activateMarket(address(stock), address(lend));
        registry.activateMarket(address(secondStock), address(secondLend));
        feed.setPrice(250e8);
        secondFeed.setPrice(100e8);

        usdc.mint(msg.sender, 200_000e6);
        usdc.approve(address(lend), 100_000e6);
        lend.fundMarket(100_000e6);
        usdc.approve(address(secondLend), 100_000e6);
        secondLend.fundMarket(100_000e6);
        stock.mint(msg.sender, 10_000 ether);
        secondStock.mint(msg.sender, 10_000 ether);
        vm.stopBroadcast();

        console.log("MockPriceFeed (mAAPL $250):", address(feed));
        console.log("MockPriceFeed (mTSLA $100):", address(secondFeed));
        console.log("MockStockToken (mAAPL):", address(stock));
        console.log("MockStockToken (mTSLA):", address(secondStock));
        console.log("MockUSDC:", address(usdc));
        console.log("StonkLend:", address(lend));
        console.log("StonkLend (mTSLA):", address(secondLend));
        console.log("AssetDiscoveryRegistry:", address(registry));
        console.log("Deployer (owns the mocks):", msg.sender);
    }
}
