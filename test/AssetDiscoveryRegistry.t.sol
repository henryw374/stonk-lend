// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";
import {MockStockToken} from "../src/MockStockToken.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {StonkLend} from "../src/StonkLend.sol";

contract AssetDiscoveryRegistryTest is Test {
    AssetDiscoveryRegistry public registry;
    MockStockToken public stock;
    MockUSDC public usdc;
    MockPriceFeed public feed;
    StonkLend public market;

    address public governance = makeAddr("governance");
    address public observer = makeAddr("observer");

    function setUp() public {
        vm.prank(governance);
        registry = new AssetDiscoveryRegistry(2 days);
        stock = new MockStockToken();
        usdc = new MockUSDC();
        feed = new MockPriceFeed(250e8);
        market = new StonkLend(address(stock), address(usdc), address(feed));
    }

    function testDiscoveryMetadataDoesNotGrantEligibilityOrMarketAccess() public {
        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        vm.prank(observer);
        registry.recordDiscovery(
            discoveryId,
            address(stock),
            "mAAPL",
            "Mock Tokenized AAPL",
            "https://example.test/mAAPL"
        );

        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.Discovered));
        assertFalse(registry.isEligibleAsset(address(stock)));
        assertEq(registry.marketOf(address(stock)), address(0));
        assertFalse(registry.isEligibleMarket(address(market)));
    }

    function testApprovalAndActivationAreGovernedAndObservable() public {
        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        vm.prank(observer);
        registry.recordDiscovery(discoveryId, address(stock), "mAAPL", "Mock Tokenized AAPL", "uri");

        vm.prank(observer);
        vm.expectRevert(AssetDiscoveryRegistry.NotRiskGovernance.selector);
        registry.approveAsset(address(stock), address(feed));

        vm.prank(governance);
        registry.approveAsset(address(stock), address(feed));
        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.Approved));
        assertFalse(registry.isEligibleAsset(address(stock)));

        vm.prank(governance);
        registry.activateMarket(address(stock), address(market));
        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.Active));
        assertTrue(registry.isEligibleAsset(address(stock)));
        assertTrue(registry.isEligibleMarket(address(market)));
    }

    function testCandidateCanAwaitReviewWithoutBecomingEligible() public {
        vm.prank(observer);
        registry.recordDiscovery(keccak256("coinbase:mAAPL"), address(stock), "mAAPL", "Mock Tokenized AAPL", "uri");
        vm.prank(governance);
        registry.setReviewStatus(address(stock), AssetDiscoveryRegistry.AssetStatus.PendingReview);

        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.PendingReview));
        assertFalse(registry.isEligibleAsset(address(stock)));
        assertEq(registry.marketOf(address(stock)), address(0));
    }

    function testDuplicateUnsupportedAndRevokedAssetsCannotConflict() public {
        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        vm.prank(observer);
        registry.recordDiscovery(discoveryId, address(stock), "mAAPL", "Mock Tokenized AAPL", "uri");

        vm.prank(observer);
        vm.expectRevert(AssetDiscoveryRegistry.DuplicateDiscovery.selector);
        registry.recordDiscovery(discoveryId, address(stock), "mAAPL", "Mock Tokenized AAPL", "uri");

        vm.prank(governance);
        registry.approveAsset(address(stock), address(feed));
        vm.prank(governance);
        registry.activateMarket(address(stock), address(market));

        vm.prank(governance);
        registry.revokeAsset(address(stock), keccak256("issuer review"));
        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.Revoked));
        assertFalse(registry.isEligibleAsset(address(stock)));
        assertEq(registry.marketOf(address(stock)), address(market));
    }

    function testActiveMarketsCanBeEnumeratedForMarketSelection() public {
        MockStockToken secondStock = new MockStockToken();
        MockPriceFeed secondFeed = new MockPriceFeed(100e8);
        StonkLend secondMarket = new StonkLend(address(secondStock), address(usdc), address(secondFeed));
        vm.prank(observer);
        registry.recordDiscovery(
            keccak256("coinbase:mAAPL"),
            address(stock),
            "mAAPL",
            "Mock Tokenized AAPL",
            "testnet://mAAPL"
        );
        vm.prank(observer);
        registry.recordDiscovery(
            keccak256("coinbase:mTSLA"),
            address(secondStock),
            "mTSLA",
            "Mock Tokenized TSLA",
            "testnet://mTSLA"
        );
        vm.prank(governance);
        registry.approveAsset(address(stock), address(feed));
        vm.prank(governance);
        registry.approveAsset(address(secondStock), address(secondFeed));
        vm.prank(governance);
        registry.activateMarket(address(stock), address(market));
        vm.prank(governance);
        registry.activateMarket(address(secondStock), address(secondMarket));

        (address[] memory assets, address[] memory markets) = registry.getActiveMarkets();
        assertEq(assets.length, 2);
        assertEq(markets.length, 2);
        assertEq(assets[0], address(stock));
        assertEq(markets[0], address(market));
        assertEq(assets[1], address(secondStock));
        assertEq(markets[1], address(secondMarket));
    }
}
