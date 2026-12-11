// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {MockFaucet} from "../src/sepolia/MockFaucet.sol";
import {StonkLend} from "../src/StonkLend.sol";
import {StonkLendFactory} from "../src/StonkLendFactory.sol";
import {MockPriceFeed} from "../src/sepolia/MockPriceFeed.sol";
import {MockStockToken} from "../src/sepolia/MockStockToken.sol";
import {MockUSDC} from "../src/sepolia/MockUSDC.sol";

/// @notice Deploy the isolated mock markets and public faucet to Base Sepolia.
/// Run with:
///   forge script script/DeployBaseSepolia.s.sol --rpc-url $BASE_SEPOLIA_RPC_URL \
///     --private-key $PRIVATE_KEY --broadcast --verify \
///     --etherscan-api-key $BASESCAN_API_KEY
/// The deployer funds the markets and owns the mock price feeds. The faucet
/// owns the mock tokens after deployment and allows one claim per hour.
contract DeployBaseSepolia is Script {
    function run() external {
        uint256 governanceDelay = vm.envOr("GOVERNANCE_DELAY", uint256(0));

        vm.startBroadcast();
        MockPriceFeed feed = new MockPriceFeed(250e8);
        MockPriceFeed secondFeed = new MockPriceFeed(100e8);
        MockStockToken stock = new MockStockToken();
        MockStockToken secondStock = new MockStockToken();
        MockUSDC usdc = new MockUSDC();
        MockFaucet faucet = new MockFaucet(address(usdc), address(stock), address(secondStock));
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
        _seedConfiguredWallets(address(usdc), address(stock), address(secondStock));

        stock.transferOwnership(address(faucet));
        secondStock.transferOwnership(address(faucet));
        usdc.transferOwnership(address(faucet));
        vm.stopBroadcast();

        _writeFrontendEnv(address(registry), address(faucet));

        console.log("MockPriceFeed (mAAPL $250):", address(feed));
        console.log("MockPriceFeed (mTSLA $100):", address(secondFeed));
        console.log("MockStockToken (mAAPL):", address(stock));
        console.log("MockStockToken (mTSLA):", address(secondStock));
        console.log("MockUSDC:", address(usdc));
        console.log("MockFaucet:", address(faucet));
        console.log("StonkLend (mAAPL):", address(lend));
        console.log("StonkLend (mTSLA):", address(secondLend));
        console.log("StonkLend implementation:", factory.implementation());
        console.log("StonkLend factory:", address(factory));
        console.log("AssetDiscoveryRegistry:", address(registry));
        console.log("Deployer / risk governance:", msg.sender);
    }

    function _seedDemo(address usdc, address lend, address secondLend, address stock, address secondStock)
        internal
    {
        MockUSDC(usdc).mint(msg.sender, 200_000e6);
        MockUSDC(usdc).approve(lend, 100_000e6);
        StonkLend(lend).fundMarket(100_000e6);
        MockUSDC(usdc).approve(secondLend, 100_000e6);
        StonkLend(secondLend).fundMarket(100_000e6);
        MockStockToken(stock).mint(msg.sender, 10_000 ether);
        MockStockToken(secondStock).mint(msg.sender, 10_000 ether);
    }

    function _seedConfiguredWallets(address usdc, address stock, address secondStock) internal {
        _seedWallet(vm.envOr("SEED_WALLET_B", address(0)), usdc, stock, secondStock);
        _seedWallet(vm.envOr("SEED_WALLET_C", address(0)), usdc, stock, secondStock);
        _seedWallet(vm.envOr("SEED_WALLET_D", address(0)), usdc, stock, secondStock);
        _seedWallet(vm.envOr("SEED_WALLET_E", address(0)), usdc, stock, secondStock);
    }

    function _seedWallet(address wallet, address usdc, address stock, address secondStock) internal {
        if (wallet == address(0)) return;
        MockUSDC(usdc).mint(wallet, 25_000e6);
        MockStockToken(stock).mint(wallet, 100 ether);
        MockStockToken(secondStock).mint(wallet, 100 ether);
    }

    function _writeFrontendEnv(address registry, address faucet) internal {
        vm.writeFile(
            frontendEnvPath(),
            string.concat(
                "# Generated by DeployBaseSepolia.s.sol.\n",
                "VITE_CHAIN_ID=",
                vm.toString(vm.envOr("FRONTEND_CHAIN_ID", uint256(84532))),
                "\n",
                "VITE_RPC_URL=",
                vm.envOr("FRONTEND_RPC_URL", string("https://sepolia.base.org")),
                "\n",
                "VITE_ASSET_DISCOVERY_REGISTRY_ADDRESS=",
                vm.toString(registry),
                "\n",
                "VITE_MOCK_FAUCET_ADDRESS=",
                vm.toString(faucet),
                "\n"
            )
        );
        console.log("Frontend env:", frontendEnvPath());
    }

    function frontendEnvPath() internal view returns (string memory) {
        return vm.envOr("FRONTEND_ENV_PATH", string("frontend/.env"));
    }
}
