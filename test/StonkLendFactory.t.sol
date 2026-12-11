// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {MockPriceFeed} from "../src/sepolia/MockPriceFeed.sol";
import {MockStockToken} from "../src/sepolia/MockStockToken.sol";
import {MockUSDC} from "../src/sepolia/MockUSDC.sol";
import {StonkLend} from "../src/StonkLend.sol";
import {StonkLendFactory} from "../src/StonkLendFactory.sol";

contract StonkLendV2 is StonkLend {
    function version() external pure returns (uint256) {
        return 2;
    }
}

contract StonkLendFactoryTest is Test {
    MockStockToken public stock;
    MockUSDC public usdc;
    MockPriceFeed public feed;
    AssetDiscoveryRegistry public registry;
    StonkLendFactory public factory;
    address public observer = makeAddr("observer");

    function setUp() public {
        stock = new MockStockToken();
        usdc = new MockUSDC();
        feed = new MockPriceFeed(250e8);
        registry = new AssetDiscoveryRegistry(1 days, address(usdc));
        factory = new StonkLendFactory(address(new StonkLend()));
    }

    function testMarketAddressIsPredictableAndDiscoverable() public {
        address predictedByObserver;
        vm.prank(observer);
        predictedByObserver =
            factory.predictMarketAddress(address(stock), address(usdc), address(feed), address(registry));

        address deployed = factory.deployMarket(address(stock), address(usdc), address(feed), address(registry));
        bytes32 marketSalt = factory.marketSalt(address(stock), address(usdc));

        assertEq(deployed, predictedByObserver);
        assertEq(factory.marketOf(marketSalt), deployed);
        assertEq(address(StonkLend(deployed).eligibleAsset()), address(stock));
        assertEq(address(StonkLend(deployed).canonicalStablecoin()), address(usdc));
    }

    function testMarketCanBeUpgradedByRiskGovernanceWithoutLosingState() public {
        StonkLend market = _deployMarket();
        StonkLendV2 implementation = new StonkLendV2();

        vm.prank(observer);
        vm.expectRevert(StonkLend.NotRiskGovernance.selector);
        market.upgradeToAndCall(address(implementation), bytes(""));

        market.upgradeToAndCall(address(implementation), bytes(""));

        assertEq(StonkLendV2(address(market)).version(), 2);
        assertEq(address(market.eligibleAsset()), address(stock));
        assertEq(address(market.canonicalStablecoin()), address(usdc));
        assertEq(market.marketId(), keccak256(abi.encode(address(stock), address(usdc))));
    }

    function testDuplicateMarketIdentityCannotBeDeployed() public {
        _deployMarket();
        vm.expectRevert(StonkLendFactory.MarketAlreadyDeployed.selector);
        factory.deployMarket(address(stock), address(usdc), address(feed), address(registry));
    }

    function _deployMarket() internal returns (StonkLend) {
        return StonkLend(factory.deployMarket(address(stock), address(usdc), address(feed), address(registry)));
    }
}
