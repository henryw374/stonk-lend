// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {StonkLend} from "../src/StonkLend.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {MockStockToken} from "../test/MockStockToken.sol";
import {MockUSDC} from "../test/MockUSDC.sol";
import {MockPriceFeed} from "../test/MockPriceFeed.sol";
import {StonkLendFactory} from "../src/StonkLendFactory.sol";

/// @notice Base Sepolia mock deploy (chain id 84532). Run:
///   export SEPOLIA_RPC_URL=... PRIVATE_KEY=...
///   forge script script/Deploy.s.sol --rpc-url $SEPOLIA_RPC_URL \
///     --private-key $PRIVATE_KEY --broadcast --verify \
///     --etherscan-api-key $BASESCAN_API_KEY
/// Deploys two isolated mock markets, funds each with 100,000 mock USDC and
/// mints demo collateral for both markets. Never use a mainnet key or real funds.
contract Deploy is Script {
    function run() external {
        uint256 governanceDelay = vm.envOr("GOVERNANCE_DELAY", uint256(0));
        vm.startBroadcast();
        MockPriceFeed feed = new MockPriceFeed(250e8); // mAAPL starts at $250
        MockPriceFeed secondFeed = new MockPriceFeed(100e8); // mTSLA starts at $100
        MockStockToken stock = new MockStockToken();
        MockStockToken secondStock = new MockStockToken();
        MockUSDC usdc = new MockUSDC();
        AssetDiscoveryRegistry registry = new AssetDiscoveryRegistry(governanceDelay, address(usdc));
        StonkLend implementation = new StonkLend();
        StonkLendFactory factory = new StonkLendFactory(address(implementation));
        registry.setFactory(address(factory));

        registry.recordDiscovery(
            keccak256("coinbase:mAAPL"),
            address(stock),
            address(feed),
            "mAAPL",
            "Mock Tokenized AAPL",
            "testnet://mock-mAAPL"
        );
        registry.recordDiscovery(
            keccak256("coinbase:mTSLA"),
            address(secondStock),
            address(secondFeed),
            "mTSLA",
            "Mock Tokenized TSLA",
            "testnet://mock-mTSLA"
        );

        StonkLend lend = StonkLend(registry.activateMarket(address(stock)));
        StonkLend secondLend = StonkLend(registry.activateMarket(address(secondStock)));
        _seedDemo(address(usdc), address(lend), address(secondLend), address(stock), address(secondStock));
        vm.stopBroadcast();

        console.log("MockPriceFeed (mAAPL $250):", address(feed));
        console.log("MockPriceFeed (mTSLA $100):", address(secondFeed));
        console.log("MockStockToken (mAAPL):", address(stock));
        console.log("MockStockToken (mTSLA):", address(secondStock));
        console.log("MockUSDC:", address(usdc));
        console.log("StonkLend:", address(lend));
        console.log("StonkLend (mTSLA):", address(secondLend));
        console.log("StonkLend implementation:", factory.implementation());
        console.log("StonkLend factory:", address(factory));
        console.log("AssetDiscoveryRegistry:", address(registry));
        console.log("Deployer (owns the mocks):", msg.sender);
    }

    function _seedDemo(address usdc, address lend, address secondLend, address stock, address secondStock) internal {
        MockUSDC(usdc).mint(msg.sender, 200_000e6);
        MockUSDC(usdc).approve(lend, 100_000e6);
        StonkLend(lend).fundMarket(100_000e6);
        MockUSDC(usdc).approve(secondLend, 100_000e6);
        StonkLend(secondLend).fundMarket(100_000e6);
        MockStockToken(stock).mint(msg.sender, 10_000 ether);
        MockStockToken(secondStock).mint(msg.sender, 10_000 ether);
    }
}
