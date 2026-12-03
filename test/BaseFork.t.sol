// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {StonkLend, AggregatorV3Interface} from "../src/StonkLend.sol";
import {StonkLendFactory} from "../src/StonkLendFactory.sol";

contract BaseForkTest is Test {
    address internal constant BASE_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address internal constant USDC_WHALE = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb; // Morpho Blue on Base

    // Real Coinbase B20 tokenized equities & Chainlink NAV feeds on Base Mainnet
    address internal constant TSLAC = 0xb2000000000000000000001e800a7f5189430cD0;
    address internal constant TSLAC_FEED = 0xFaf869185383a24F8cb00e27BdA6b63B9905DCb4;
    address internal constant TSLAC_WHALE = 0x51C72848c68a965f66FA7a88855F9f7784502a7F;

    address internal constant AAPLC = 0xb200000000000000000000C2e324d24d7eEcd1fb;
    address internal constant AAPLC_FEED = 0x787f13dEa48Db0897CbCDD985de77809D837F988;
    address internal constant AAPLC_WHALE = 0xF5FCB9CDAFcE67d50AfEf298F88E709d2B946BA6;

    address internal constant NVDAC = 0xb20000000000000000000078ee7ce2fE4908108C;
    address internal constant NVDAC_FEED = 0x04689a41629776563E6822F76f2e57D148d28513;
    address internal constant NVDAC_WHALE = 0xF668e21993f0ACd7ab00BB1cFbAeD0df28A3C8EC;

    address internal constant GOOGLC = 0xb2000000000000000000002D0BA3164cc74f58B7;
    address internal constant GOOGLC_FEED = 0x5bF49E0ffA937CE2FfF033c739aD7C634c4D34F2;

    AssetDiscoveryRegistry public registry;
    StonkLendFactory public factory;

    address public governance = makeAddr("governance");
    address public borrower = makeAddr("borrower");
    address public lp = makeAddr("lp");

    function setUp() public {
        string memory rpcUrl = vm.envOr("BASE_MAINNET_RPC_URL", string("https://mainnet.base.org"));
        vm.createSelectFork(rpcUrl);

        vm.startPrank(governance);
        registry = new AssetDiscoveryRegistry(0, BASE_USDC);
        factory = new StonkLendFactory(address(new StonkLend()));
        registry.setFactory(address(factory));

        AssetDiscoveryRegistry.DiscoveryInput[] memory entries = new AssetDiscoveryRegistry.DiscoveryInput[](4);
        entries[0] = AssetDiscoveryRegistry.DiscoveryInput({
            discoveryId: keccak256("coinbase:b20:TSLAc"),
            asset: TSLAC,
            oracle: TSLAC_FEED,
            symbol: "TSLAc",
            name: "Tesla, Inc.",
            metadataUri: "https://api.coinbase.com/v1/tokenized-stocks"
        });
        entries[1] = AssetDiscoveryRegistry.DiscoveryInput({
            discoveryId: keccak256("coinbase:b20:AAPLc"),
            asset: AAPLC,
            oracle: AAPLC_FEED,
            symbol: "AAPLc",
            name: "Apple Inc.",
            metadataUri: "https://api.coinbase.com/v1/tokenized-stocks"
        });
        entries[2] = AssetDiscoveryRegistry.DiscoveryInput({
            discoveryId: keccak256("coinbase:b20:NVDAc"),
            asset: NVDAC,
            oracle: NVDAC_FEED,
            symbol: "NVDAc",
            name: "NVIDIA Corporation",
            metadataUri: "https://api.coinbase.com/v1/tokenized-stocks"
        });
        entries[3] = AssetDiscoveryRegistry.DiscoveryInput({
            discoveryId: keccak256("coinbase:b20:GOOGLc"),
            asset: GOOGLC,
            oracle: GOOGLC_FEED,
            symbol: "GOOGLc",
            name: "Alphabet Inc.",
            metadataUri: "https://api.coinbase.com/v1/tokenized-stocks"
        });
        registry.recordDiscoveryBatch(entries);
        vm.stopPrank();
    }

    function testForkCatalogedB20AssetsAreAutomaticallyEligible() public view {
        assertTrue(registry.isEligibleAsset(TSLAC));
        assertTrue(registry.isEligibleAsset(AAPLC));
        assertTrue(registry.isEligibleAsset(NVDAC));
        assertTrue(registry.isEligibleAsset(GOOGLC));
        assertEq(IERC20Metadata(TSLAC).decimals(), 8);
        assertEq(IERC20Metadata(BASE_USDC).decimals(), 6);
        assertEq(AggregatorV3Interface(TSLAC_FEED).decimals(), 8);

        (address[] memory assets, string[] memory symbols,,,, AssetDiscoveryRegistry.AssetStatus[] memory statuses) =
            registry.getCatalog();
        assertEq(assets.length, 4);
        assertEq(symbols[0], "TSLAc");
        assertEq(uint8(statuses[0]), uint8(AssetDiscoveryRegistry.AssetStatus.Eligible));
    }

    function testForkPermissionlessActivationAndBorrowRepayWithRealB20AndUsdc() public {
        // Any user can activate a cataloged B20 market in 1 tx without governance approval.
        vm.prank(borrower);
        StonkLend market = StonkLend(registry.activateMarket(TSLAC));

        assertTrue(registry.isEligibleMarket(address(market)));
        assertEq(market.assetDecimals(), 8);
        assertEq(market.oracleDecimals(), 8);

        uint256 navPrice = market.price();
        assertGt(navPrice, 0);

        // Impersonate Base Mainnet whales for real USDC and real TSLAc.
        uint256 lpFunding = 50_000e6;
        vm.prank(USDC_WHALE);
        IERC20(BASE_USDC).transfer(lp, lpFunding);

        uint256 collateralAmount = 10e8; // 10 TSLAc (8 decimals)
        vm.prank(TSLAC_WHALE);
        IERC20(TSLAC).transfer(borrower, collateralAmount);

        vm.startPrank(lp);
        IERC20(BASE_USDC).approve(address(market), lpFunding);
        market.supply(lpFunding);
        vm.stopPrank();

        vm.startPrank(borrower);
        IERC20(TSLAC).approve(address(market), collateralAmount);
        market.deposit(collateralAmount);

        uint256 maxBorrow = market.maxBorrowable(borrower);
        assertGt(maxBorrow, 0);
        uint256 borrowAmount = maxBorrow / 2;
        market.borrow(borrowAmount);
        assertEq(IERC20(BASE_USDC).balanceOf(borrower), borrowAmount);

        // Accrue interest over 12 hours (within 72h maxPriceAge) and repay in full.
        vm.warp(block.timestamp + 12 hours);
        uint256 owed = market.debtWithInterest(borrower);
        assertGt(owed, borrowAmount);

        vm.stopPrank();
        vm.prank(USDC_WHALE);
        IERC20(BASE_USDC).transfer(borrower, owed - borrowAmount);

        vm.startPrank(borrower);
        IERC20(BASE_USDC).approve(address(market), owed);
        market.repay(owed);
        assertEq(market.debtWithInterest(borrower), 0);

        market.withdraw(collateralAmount);
        assertEq(IERC20(TSLAC).balanceOf(borrower), collateralAmount);
        vm.stopPrank();
    }

    function testForkMultiAssetB20IsolationAndEmergencyRevocation() public {
        vm.prank(lp);
        StonkLend aaplMarket = StonkLend(registry.activateMarket(AAPLC));
        vm.prank(borrower);
        StonkLend nvdaMarket = StonkLend(registry.activateMarket(NVDAC));

        vm.startPrank(USDC_WHALE);
        IERC20(BASE_USDC).transfer(lp, 100_000e6);
        vm.stopPrank();

        vm.startPrank(lp);
        IERC20(BASE_USDC).approve(address(aaplMarket), 50_000e6);
        aaplMarket.supply(50_000e6);
        IERC20(BASE_USDC).approve(address(nvdaMarket), 50_000e6);
        nvdaMarket.supply(50_000e6);
        vm.stopPrank();

        vm.prank(AAPLC_WHALE);
        IERC20(AAPLC).transfer(borrower, 10e8);
        vm.prank(NVDAC_WHALE);
        IERC20(NVDAC).transfer(borrower, 20e8);

        vm.startPrank(borrower);
        IERC20(AAPLC).approve(address(aaplMarket), 10e8);
        aaplMarket.deposit(10e8);
        aaplMarket.borrow(500e6);

        IERC20(NVDAC).approve(address(nvdaMarket), 20e8);
        nvdaMarket.deposit(20e8);
        nvdaMarket.borrow(500e6);
        vm.stopPrank();

        // Emergency revocation of AAPLc blocks new AAPLc exposure while leaving NVDAc active.
        vm.startPrank(governance);
        registry.revokeAsset(AAPLC, keccak256("nav-halt"));
        registry.executeAssetRevocation(AAPLC);
        vm.stopPrank();

        assertFalse(registry.isEligibleAsset(AAPLC));
        assertFalse(registry.isEligibleMarket(address(aaplMarket)));
        assertTrue(registry.isEligibleMarket(address(nvdaMarket)));

        vm.prank(borrower);
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        aaplMarket.borrow(100e6);

        // Repayment on revoked market still succeeds, and NVDAc market continues operating normally.
        vm.startPrank(borrower);
        IERC20(BASE_USDC).approve(address(aaplMarket), 500e6);
        aaplMarket.repay(500e6);
        nvdaMarket.borrow(100e6);
        vm.stopPrank();

        assertEq(aaplMarket.debtWithInterest(borrower), 0);
        assertEq(nvdaMarket.debtWithInterest(borrower), 600e6);
    }
}
