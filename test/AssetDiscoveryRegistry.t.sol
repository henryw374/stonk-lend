// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {MockPriceFeed} from "../src/sepolia/MockPriceFeed.sol";
import {MockStockToken} from "../src/sepolia/MockStockToken.sol";
import {MockUSDC} from "../src/sepolia/MockUSDC.sol";
import {StonkLend} from "../src/StonkLend.sol";
import {StonkLendFactory} from "../src/StonkLendFactory.sol";

contract RevertingMetadataToken {
    fallback() external {
        revert();
    }
}

contract AssetDiscoveryRegistryTest is Test {
    AssetDiscoveryRegistry public registry;
    MockStockToken public stock;
    MockUSDC public usdc;
    MockPriceFeed public feed;
    StonkLendFactory public factory;

    address public governance = makeAddr("governance");
    address public user = makeAddr("user");

    function setUp() public {
        stock = new MockStockToken();
        usdc = new MockUSDC();
        feed = new MockPriceFeed(250e8);
        vm.startPrank(governance);
        registry = new AssetDiscoveryRegistry(2 days, address(usdc));
        factory = new StonkLendFactory(address(new StonkLend()));
        registry.setFactory(address(factory));
        vm.stopPrank();
    }

    function testCatalogedAssetIsEligibleButRequiresActivationBeforeMarketUse() public {
        vm.prank(governance);
        StonkLend unattached = StonkLend(factory.deployMarket(address(stock), address(usdc), address(feed), address(registry)));

        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        vm.prank(governance);
        registry.recordDiscovery(
            discoveryId, address(stock), address(feed), "mAAPL", "Mock Tokenized AAPL", "https://example.test/mAAPL"
        );

        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.Eligible));
        assertTrue(registry.isEligibleAsset(address(stock)));
        assertEq(registry.marketOf(address(stock)), address(0));
        assertFalse(registry.isEligibleMarket(address(unattached)));

        vm.expectRevert(StonkLend.MarketNotActive.selector);
        vm.prank(user);
        unattached.deposit(1);
    }

    function testActivationRequiresCanonicalStablecoin() public {
        MockUSDC arbitraryStablecoin = new MockUSDC();
        vm.prank(governance);
        StonkLend wrongMarket =
            StonkLend(factory.deployMarket(address(stock), address(arbitraryStablecoin), address(feed), address(registry)));
        vm.prank(governance);
        registry.recordDiscovery(
            keccak256("canonical-check"), address(stock), address(feed), "mAAPL", "Mock Tokenized AAPL", "uri"
        );
        vm.prank(governance);
        vm.expectRevert(AssetDiscoveryRegistry.InvalidMarket.selector);
        registry.attachMarket(address(stock), address(wrongMarket));
    }

    function testAnyUserCanPermissionlesslyActivateCatalogedMarketInOneTx() public {
        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        vm.prank(governance);
        registry.recordDiscovery(
            discoveryId, address(stock), address(feed), "mAAPL", "Mock Tokenized AAPL", "uri"
        );

        assertTrue(registry.isEligibleAsset(address(stock)));
        assertEq(registry.marketOf(address(stock)), address(0));

        vm.prank(user);
        address deployed = registry.activateMarket(address(stock));

        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.Active));
        assertEq(registry.marketOf(address(stock)), deployed);
        assertTrue(registry.isEligibleAsset(address(stock)));
        assertTrue(registry.isEligibleMarket(deployed));
        assertEq(address(StonkLend(deployed).eligibleAsset()), address(stock));
        assertEq(address(StonkLend(deployed).oracle()), address(feed));
        assertEq(StonkLend(deployed).riskGovernance(), governance);
    }

    function testUserActionActivatesMarketAndQueuesBorrowAtomically() public {
        vm.prank(governance);
        registry.recordDiscovery(
            keccak256("coinbase:mAAPL"), address(stock), address(feed), "mAAPL", "Mock Tokenized AAPL", "uri"
        );
        stock.mint(user, 10 ether);
        vm.startPrank(user);
        stock.approve(address(registry), type(uint256).max);
        address deployed = registry.activateAndDepositBorrow(address(stock), 10 ether, type(uint256).max);
        vm.stopPrank();

        StonkLend market = StonkLend(deployed);
        assertEq(market.getCollateralBalance(user), 10 ether);
        assertGt(market.pendingBorrow(user), 0);
        assertEq(market.debtWithInterest(user), 0);
    }

    function testCombinedActionRollsBackActivationOnFailure() public {
        vm.prank(governance);
        registry.recordDiscovery(
            keccak256("coinbase:mAAPL"), address(stock), address(feed), "mAAPL", "Mock Tokenized AAPL", "uri"
        );
        vm.prank(user);
        vm.expectRevert(StonkLend.ZeroAmount.selector);
        registry.activateAndDepositBorrow(address(stock), 0, type(uint256).max);
        assertEq(registry.marketOf(address(stock)), address(0));
    }

    function testUnregisteredAssetCannotBeActivated() public {
        vm.prank(user);
        vm.expectRevert(AssetDiscoveryRegistry.InvalidMarket.selector);
        registry.activateMarket(address(stock));
    }

    function testDuplicateUnsupportedAndRevokedAssetsCannotConflict() public {
        bytes32 discoveryId = keccak256("coinbase:mAAPL");
        vm.prank(governance);
        registry.recordDiscovery(
            discoveryId, address(stock), address(feed), "mAAPL", "Mock Tokenized AAPL", "uri"
        );

        vm.prank(governance);
        vm.expectRevert(
            abi.encodeWithSelector(
                AssetDiscoveryRegistry.DuplicateDiscovery.selector,
                0,
                discoveryId,
                address(stock),
                discoveryId,
                address(stock)
            )
        );
        registry.recordDiscovery(
            discoveryId, address(stock), address(feed), "mAAPL", "Mock Tokenized AAPL", "uri"
        );

        vm.prank(user);
        address activatedMarket = registry.activateMarket(address(stock));

        vm.prank(governance);
        registry.revokeAsset(address(stock), keccak256("issuer review"));
        vm.warp(block.timestamp + registry.governanceDelay());
        vm.prank(governance);
        registry.executeAssetRevocation(address(stock));

        assertEq(uint8(registry.assetStatus(address(stock))), uint8(AssetDiscoveryRegistry.AssetStatus.Revoked));
        assertFalse(registry.isEligibleAsset(address(stock)));
        assertFalse(registry.isEligibleMarket(activatedMarket));
        assertEq(registry.marketOf(address(stock)), activatedMarket);
    }

    function testInvalidDiscoveryIdentifiesTheCatalogEntryAndMetadataFailure() public {
        RevertingMetadataToken invalidAsset = new RevertingMetadataToken();
        bytes32 discoveryId = keccak256("coinbase:invalid");

        vm.prank(governance);
        vm.expectRevert(
            abi.encodeWithSelector(
                AssetDiscoveryRegistry.InvalidDiscovery.selector,
                0,
                discoveryId,
                address(invalidAsset),
                address(feed),
                "invalid",
                bytes32("ASSET_DECIMALS_CALL_FAILED")
            )
        );
        registry.recordDiscovery(
            discoveryId, address(invalidAsset), address(feed), "invalid", "Invalid asset", "test://invalid"
        );
    }

    function testCatalogAndActiveMarketsCanBeEnumerated() public {
        MockStockToken secondStock = new MockStockToken();
        MockPriceFeed secondFeed = new MockPriceFeed(100e8);

        AssetDiscoveryRegistry.DiscoveryInput[] memory batch = new AssetDiscoveryRegistry.DiscoveryInput[](2);
        batch[0] = AssetDiscoveryRegistry.DiscoveryInput({
            discoveryId: keccak256("coinbase:mAAPL"),
            asset: address(stock),
            oracle: address(feed),
            symbol: "mAAPL",
            name: "Mock Tokenized AAPL",
            metadataUri: "testnet://mAAPL"
        });
        batch[1] = AssetDiscoveryRegistry.DiscoveryInput({
            discoveryId: keccak256("coinbase:mTSLA"),
            asset: address(secondStock),
            oracle: address(secondFeed),
            symbol: "mTSLA",
            name: "Mock Tokenized TSLA",
            metadataUri: "testnet://mTSLA"
        });

        vm.prank(governance);
        registry.recordDiscoveryBatch(batch);

        vm.prank(user);
        address firstMarket = registry.activateMarket(address(stock));

        (
            address[] memory catalogAssets,
            string[] memory symbols,
            string[] memory names,
            address[] memory oracles,
            address[] memory catalogMarkets,
            AssetDiscoveryRegistry.AssetStatus[] memory statuses
        ) = registry.getCatalog();
        assertEq(catalogAssets.length, 2);
        assertEq(symbols[0], "mAAPL");
        assertEq(names[1], "Mock Tokenized TSLA");
        assertEq(oracles[1], address(secondFeed));
        assertEq(catalogMarkets[0], firstMarket);
        assertEq(catalogMarkets[1], address(0));
        assertEq(uint8(statuses[0]), uint8(AssetDiscoveryRegistry.AssetStatus.Active));
        assertEq(uint8(statuses[1]), uint8(AssetDiscoveryRegistry.AssetStatus.Eligible));

        vm.prank(user);
        address secondMarket = registry.activateMarket(address(secondStock));

        (address[] memory assets, address[] memory markets) = registry.getActiveMarkets();
        assertEq(assets.length, 2);
        assertEq(markets.length, 2);
        assertEq(assets[0], address(stock));
        assertEq(markets[0], firstMarket);
        assertEq(assets[1], address(secondStock));
        assertEq(markets[1], secondMarket);
    }
}
