// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {StonkLend, AggregatorV3Interface} from "../src/StonkLend.sol";
import {MockStockToken} from "../src/MockStockToken.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";

contract StonkLendTest is Test {
    event AuctionSettled(
        uint256 indexed auctionId,
        address indexed borrower,
        address indexed liquidator,
        uint256 collateralAmount,
        uint256 payment
    );
    event BadDebtRecovered(address indexed payer, uint256 amount, uint256 remaining);

    StonkLend public market;
    MockStockToken public stock;
    MockUSDC public usdc;
    MockPriceFeed public feed;
    AssetDiscoveryRegistry public registry;

    address public borrower = makeAddr("borrower");
    address public other = makeAddr("other");

    function setUp() public {
        stock = new MockStockToken();
        usdc = new MockUSDC();
        feed = new MockPriceFeed(250e8);
        registry = new AssetDiscoveryRegistry(1, address(usdc));
        market = new StonkLend(address(stock), address(usdc), address(feed), address(registry));
        _register(stock, address(feed), market);

        usdc.mint(address(this), 100_000e6);
        usdc.approve(address(market), type(uint256).max);
        market.fundMarket(100_000e6);

        stock.mint(borrower, 100 ether);
        usdc.mint(borrower, 10_000e6);
        vm.startPrank(borrower);
        stock.approve(address(market), type(uint256).max);
        usdc.approve(address(market), type(uint256).max);
        vm.stopPrank();
    }

    function _register(MockStockToken asset, address feed_, StonkLend market_) internal {
        registry.recordDiscovery(keccak256(abi.encode(address(asset))), address(asset), "asset", "asset", "uri");
        registry.approveAsset(address(asset), feed_);
        vm.warp(block.timestamp + registry.governanceDelay());
        registry.executeAssetApproval(address(asset));
        registry.activateMarket(address(asset), address(market_));
    }

    function testBorrowerLifecycleIsIsolatedToOneMarket() public {
        assertEq(address(market.eligibleAsset()), address(stock));
        assertEq(address(market.canonicalStablecoin()), address(usdc));
        assertEq(market.marketId(), keccak256(abi.encode(address(stock), address(usdc))));
        assertEq(market.collateralValue(borrower), 0);

        vm.startPrank(borrower);
        market.deposit(10 ether);
        assertEq(market.collateralValue(borrower), 2_500e6);
        assertEq(market.maxBorrowable(borrower), 1_250e6);
        market.borrow(500e6);
        assertEq(market.debtWithInterest(borrower), 500e6);
        vm.stopPrank();

        assertEq(market.collateralValue(other), 0);
        assertEq(market.debtWithInterest(other), 0);
    }

    function testBorrowBoundaryAndUnsafeWithdrawalRevert() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        vm.expectRevert(StonkLend.ExceedsMaxLTV.selector);
        market.borrow(1_250e6 + 1);
        market.borrow(1_250e6);
        vm.expectRevert(StonkLend.WouldBreachLiquidationThreshold.selector);
        market.withdraw(3 ether);
        market.withdraw(2 ether);
        vm.stopPrank();
        assertEq(stock.balanceOf(borrower), 92 ether);
    }

    function testPartialAndFullRepaymentAndInterest() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_000e6);
        vm.warp(block.timestamp + 365 days);
        assertEq(market.pendingInterest(borrower), 50e6);
        market.repay(50e6);
        assertEq(market.debtWithInterest(borrower), 1_000e6);
        market.repay(1_000e6);
        vm.stopPrank();
        feed.setPrice(250e8);
        vm.prank(borrower);
        market.withdraw(10 ether);
        assertEq(market.debtWithInterest(borrower), 0);
        assertEq(stock.balanceOf(borrower), 100 ether);
    }

    function testWrongAssetAndUnapprovedAssetCannotEnterMarket() public {
        MockStockToken secondStock = new MockStockToken();
        secondStock.mint(borrower, 1 ether);
        vm.startPrank(borrower);
        secondStock.approve(address(market), 1 ether);
        vm.expectRevert(StonkLend.UnsupportedCollateral.selector);
        market.deposit(address(secondStock), 1 ether);
        vm.stopPrank();
    }

    function testMarketViewsExposeRiskAndPositionInUsdcUnits() public {
        (
            uint256 collateral,
            uint256 value,
            uint256 principal,
            uint256 interest,
            uint256 debt,
            uint256 hf,
            uint256 capacity
        ) = market.getMarketPosition(borrower);
        assertEq(collateral, 0);
        assertEq(value, 0);
        assertEq(principal, 0);
        assertEq(interest, 0);
        assertEq(debt, 0);
        assertEq(hf, type(uint256).max);
        assertEq(capacity, 0);
        assertEq(market.maxLtvBps(), 5_000);
        assertEq(market.liquidationThresholdBps(), 6_500);
        assertEq(market.annualInterestBps(), 500);
    }

    function testPausedCollateralBlocksRiskIncreasingActionsButAllowsRepayment() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(500e6);
        vm.stopPrank();

        stock.pause();
        vm.startPrank(borrower);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        market.deposit(1 ether);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        market.borrow(1e6);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        market.withdraw(1 ether);
        market.repay(500e6);
        vm.stopPrank();
        assertEq(market.debtWithInterest(borrower), 0);
    }

    function testImpairedMarketBlocksNewExposureButPreservesRepayment() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(500e6);
        vm.stopPrank();

        market.setMarketState(StonkLend.MarketState.Impaired);
        vm.startPrank(borrower);
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        market.borrow(1e6);
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        market.withdraw(1 ether);
        market.repay(500e6);
        vm.stopPrank();
        assertEq(market.debtWithInterest(borrower), 0);
    }

    function testGovernanceSchedulesAndActivatesBoundedRiskChangeAfterDelay() public {
        bytes32 actionId = market.scheduleRiskParameter(StonkLend.RiskParameter.MaxLtvBps, 4_000, address(0));
        assertTrue(actionId != bytes32(0));
        (uint256 value, address targetOracle, uint256 eta, bool exists) =
            market.pendingRiskChanges(StonkLend.RiskParameter.MaxLtvBps);
        assertEq(value, 4_000);
        assertEq(targetOracle, address(0));
        assertEq(eta, block.timestamp + market.governanceDelay());
        assertTrue(exists);

        vm.expectRevert(StonkLend.TimelockNotExpired.selector);
        market.executeRiskParameter(StonkLend.RiskParameter.MaxLtvBps);
        vm.warp(eta);
        market.executeRiskParameter(StonkLend.RiskParameter.MaxLtvBps);
        assertEq(market.maxLtvBps(), 4_000);
        (,,, exists) = market.pendingRiskChanges(StonkLend.RiskParameter.MaxLtvBps);
        assertFalse(exists);
    }

    function testGovernanceReplacementAndCancellationAreObservable() public {
        market.scheduleRiskParameter(StonkLend.RiskParameter.AnnualInterestBps, 700, address(0));
        market.scheduleRiskParameter(StonkLend.RiskParameter.AnnualInterestBps, 900, address(0));
        (uint256 value,,,) = market.pendingRiskChanges(StonkLend.RiskParameter.AnnualInterestBps);
        assertEq(value, 900);
        market.cancelRiskParameter(StonkLend.RiskParameter.AnnualInterestBps);
        (,,, bool exists) = market.pendingRiskChanges(StonkLend.RiskParameter.AnnualInterestBps);
        assertFalse(exists);
    }

    function testUnauthorizedCannotScheduleOrImpair() public {
        vm.startPrank(other);
        vm.expectRevert(StonkLend.NotRiskGovernance.selector);
        market.scheduleRiskParameter(StonkLend.RiskParameter.MaxLtvBps, 4_000, address(0));
        vm.expectRevert(StonkLend.NotRiskGovernance.selector);
        market.setMarketState(StonkLend.MarketState.Impaired, keccak256("oracle"));
        vm.stopPrank();
    }

    function testParameterBoundsAndEmergencyReason() public {
        vm.expectRevert(StonkLend.InvalidMarketParameters.selector);
        market.scheduleRiskParameter(StonkLend.RiskParameter.MaxLtvBps, 9_000, address(0));
        vm.expectRevert(StonkLend.InvalidMarketParameters.selector);
        market.scheduleRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps, 4_000, address(0));

        bytes32 reason = keccak256("oracle-stale");
        market.setMarketState(StonkLend.MarketState.Impaired, reason);
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Impaired));
        assertEq(uint8(market.impairmentReason()), uint8(StonkLend.ImpairmentReason.Governance));
        assertEq(market.governanceImpairmentReason(), reason);
        market.setMarketState(StonkLend.MarketState.Active, bytes32(0));
        assertEq(uint8(market.impairmentReason()), uint8(StonkLend.ImpairmentReason.None));
        assertEq(market.governanceImpairmentReason(), bytes32(0));
    }

    function testRiskControlsAreMarketScoped() public {
        MockStockToken secondStock = new MockStockToken();
        MockPriceFeed secondFeed = new MockPriceFeed(100e8);
        StonkLend secondMarket =
            new StonkLend(address(secondStock), address(usdc), address(secondFeed), address(registry));
        _register(secondStock, address(secondFeed), secondMarket);

        market.scheduleRiskParameter(StonkLend.RiskParameter.MaxLtvBps, 4_000, address(0));
        vm.warp(block.timestamp + market.governanceDelay());
        market.executeRiskParameter(StonkLend.RiskParameter.MaxLtvBps);

        assertEq(market.maxLtvBps(), 4_000);
        assertEq(secondMarket.maxLtvBps(), 5_000);
        assertEq(uint8(secondMarket.marketState()), uint8(StonkLend.MarketState.Active));
    }

    function testOracleReplacementIsTimelockedAndUpdatesMarketFeed() public {
        MockPriceFeed replacement = new MockPriceFeed(300e8);
        market.scheduleRiskParameter(StonkLend.RiskParameter.Oracle, 0, address(replacement));
        vm.warp(block.timestamp + market.governanceDelay());
        replacement.setPrice(300e8);
        market.executeRiskParameter(StonkLend.RiskParameter.Oracle);
        assertEq(address(market.oracle()), address(replacement));
        assertEq(market.price(), 300e8);
    }

    function testLiquidityProviderClaimAndWithdrawal() public {
        address provider = makeAddr("provider");
        usdc.mint(provider, 1_000e6);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(1_000e6);
        vm.stopPrank();

        assertEq(market.balanceOf(provider), 1_000e6);
        assertEq(market.liquidityClaim(provider), 1_000e6);
        assertEq(market.availableWithdrawal(provider), 1_000e6);

        vm.prank(provider);
        market.withdrawLiquidity(400e6);
        assertEq(market.liquidityClaim(provider), 600e6);
        assertEq(usdc.balanceOf(provider), 400e6);
    }

    function testUtilizationRateSnapshotChangesWithBorrowing() public {
        market.withdrawLiquidity(99_000e6);
        assertEq(market.utilizationBps(), 0);
        assertEq(market.currentBorrowRateBps(), 500);

        vm.prank(borrower);
        market.deposit(10 ether);
        vm.prank(borrower);
        market.borrow(1_000e6);

        assertGt(market.utilizationBps(), 0);
        assertGt(market.currentBorrowRateBps(), 500);
        (uint256 utilization, uint256 rate, uint256 timestamp) = market.rateSnapshot();
        assertEq(utilization, market.utilizationBps());
        assertEq(rate, market.currentBorrowRateBps());
        assertEq(timestamp, block.timestamp);
    }

    function testBorrowerInterestAndProviderClaimReconcile() public {
        address provider = makeAddr("provider");
        usdc.mint(provider, 20_000e6);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(10_000e6);
        vm.stopPrank();

        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_000e6);
        uint256 claimBefore = market.liquidityClaim(provider);
        vm.warp(block.timestamp + 365 days);
        uint256 debt = market.debtWithInterest(borrower);
        vm.stopPrank();

        assertGt(debt, 1_000e6);
        assertGt(market.liquidityClaim(provider), claimBefore);
        assertEq(market.totalAssets(), market.cashLiquidity() + debt);
    }

    function testLiquidityWithdrawalCannotExceedAvailableCash() public {
        market.withdrawLiquidity(100_000e6);
        address provider = makeAddr("provider");
        usdc.mint(provider, 1_000e6);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(1_000e6);
        vm.stopPrank();

        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_000e6);
        vm.stopPrank();

        assertEq(market.availableWithdrawal(provider), 0);
        vm.prank(provider);
        vm.expectRevert(StonkLend.InsufficientLiquidity.selector);
        market.withdrawLiquidity(1);
    }

    function testStaleOracleImpairmentIsObservableAndRequiresRecovery() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(500e6);
        vm.stopPrank();
        vm.warp(block.timestamp + market.maxPriceAge() + 1);
        market.refreshMarketState();

        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Impaired));
        assertEq(uint8(market.impairmentReason()), uint8(StonkLend.ImpairmentReason.StaleOracle));
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        vm.prank(borrower);
        market.borrow(1);

        vm.prank(borrower);
        market.repay(1);

        feed.setPrice(250e8);
        market.recoverMarket();
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Active));
        assertEq(uint8(market.impairmentReason()), uint8(StonkLend.ImpairmentReason.None));
    }

    function testPausedCollateralAutomaticallyImpairsOnlyThisMarket() public {
        stock.pause();
        market.refreshMarketState();

        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Impaired));
        assertEq(uint8(market.impairmentReason()), uint8(StonkLend.ImpairmentReason.CollateralTransfersPaused));
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        vm.prank(borrower);
        market.deposit(1 ether);

        stock.unpause();
        market.recoverMarket();
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Active));
    }

    function testInvalidOracleImpairmentCannotBeRecoveredUntilHealthy() public {
        MutableTestFeed invalidatingFeed = new MutableTestFeed(250e8);
        MockStockToken secondStock = new MockStockToken();
        StonkLend secondMarket =
            new StonkLend(address(secondStock), address(usdc), address(invalidatingFeed), address(registry));
        _register(secondStock, address(invalidatingFeed), secondMarket);
        invalidatingFeed.setInvalid(true);

        secondMarket.refreshMarketState();
        assertEq(uint8(secondMarket.marketState()), uint8(StonkLend.MarketState.Impaired));
        assertEq(uint8(secondMarket.impairmentReason()), uint8(StonkLend.ImpairmentReason.InvalidOracle));
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        secondMarket.recoverMarket();

        invalidatingFeed.setInvalid(false);
        secondMarket.recoverMarket();
        assertEq(uint8(secondMarket.marketState()), uint8(StonkLend.MarketState.Active));
    }

    function testHealthyPositionCannotStartDutchAuction() public {
        vm.prank(borrower);
        market.deposit(10 ether);
        vm.prank(borrower);
        market.borrow(500e6);

        vm.expectRevert(StonkLend.PositionHealthy.selector);
        market.startAuction(borrower, 1 ether);
    }

    function testDutchAuctionProgressesAndSupportsPartialFill() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(175e8);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, 2_000e6);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 10 ether);
        (,,,, uint256 startPrice,,,, uint256 currentPrice,) = market.getAuction(auctionId);
        assertEq(startPrice, 175e8);
        assertEq(currentPrice, 175e8);
        vm.warp(block.timestamp + market.auctionDuration() / 2);
        assertLt(market.auctionPrice(auctionId), startPrice);
        vm.stopPrank();
        feed.setPrice(175e8);
        vm.startPrank(liquidator);
        uint256 collateralBefore = stock.balanceOf(liquidator);
        uint256 debtBefore = market.debtWithInterest(borrower);
        market.buyAuction(auctionId, 1 ether);
        vm.stopPrank();

        assertGt(stock.balanceOf(liquidator), collateralBefore);
        assertLt(market.debtWithInterest(borrower), debtBefore);
        assertEq(market.getCollateralBalance(borrower), 9 ether);
    }

    function testDutchAuctionFullFillCannotExceedDebtAndEmitsSettlement() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(175e8);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, 2_000e6);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 10 ether);
        uint256 priceNow = market.auctionPrice(auctionId);
        uint256 debt = market.debtWithInterest(borrower);
        uint256 collateralToBuy = (debt * 100 * 1e18) / priceNow;
        vm.expectEmit(true, true, true, true, address(market));
        emit AuctionSettled(auctionId, borrower, liquidator, collateralToBuy, debt);
        market.buyAuction(auctionId, collateralToBuy);
        vm.stopPrank();

        (,,,,,,,,, bool active) = market.getAuction(auctionId);
        assertFalse(active);
        assertEq(market.debtWithInterest(borrower), 0);
    }

    function testAuctionRejectsOverpaymentWithoutMovingCollateral() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(175e8);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, 2_000e6);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 10 ether);
        uint256 collateralBefore = market.getCollateralBalance(borrower);
        vm.expectRevert(StonkLend.AuctionBoundsExceeded.selector);
        market.buyAuction(auctionId, 10 ether);
        vm.stopPrank();

        assertEq(market.getCollateralBalance(borrower), collateralBefore);
    }

    function testExpiredAuctionCannotSettle() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(175e8);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, 2_000e6);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 1 ether);
        vm.warp(block.timestamp + market.auctionDuration());
        vm.expectRevert(StonkLend.AuctionHasExpired.selector);
        market.buyAuction(auctionId, 1 ether);
        vm.stopPrank();

        market.expireAuction(auctionId);
        (,,,,,,,,, bool active) = market.getAuction(auctionId);
        assertFalse(active);
        assertEq(market.getCollateralBalance(borrower), 0);
        usdc.mint(address(this), market.badDebt());
        market.recoverBadDebt(market.badDebt());
        feed.setPrice(175e8);
        market.recoverMarket();
        vm.expectRevert(StonkLend.ZeroAmount.selector);
        vm.prank(borrower);
        market.withdraw(1);
    }

    function testImpairedMarketBlocksAuctionSettlementAtomically() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(175e8);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, 2_000e6);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 1 ether);
        vm.stopPrank();

        stock.pause();
        uint256 collateralBefore = market.getCollateralBalance(borrower);
        uint256 debtBefore = market.debtWithInterest(borrower);
        vm.prank(liquidator);
        vm.expectRevert(StonkLend.AuctionSettlementBlocked.selector);
        market.buyAuction(auctionId, 1 ether);
        assertEq(market.getCollateralBalance(borrower), collateralBefore);
        assertEq(market.debtWithInterest(borrower), debtBefore);
    }

    function testAuctionShortfallRecordsMarketLocalBadDebtAndEntersRecovery() public {
        address provider = makeAddr("provider");
        usdc.mint(provider, 10_000e6);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(10_000e6);
        vm.stopPrank();
        market.withdrawLiquidity(100_000e6);

        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(1e8);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, 1_000e6);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 10 ether);
        market.buyAuction(auctionId, 10 ether);
        vm.stopPrank();

        assertEq(market.debtWithInterest(borrower), 0);
        assertEq(market.badDebt(), 1_240e6);
        assertEq(market.totalBadDebtRecorded(), 1_240e6);
        assertEq(market.liquidityClaim(provider), 8_760e6);
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Recovery));
        (uint256 outstanding,, StonkLend.MarketState state) = market.badDebtRecoveryStatus();
        assertEq(outstanding, 1_240e6);
        assertEq(uint8(state), uint8(StonkLend.MarketState.Recovery));
    }

    function testAuctionExpiryRecordsShortfallWithoutSocializingOtherMarket() public {
        MockStockToken secondStock = new MockStockToken();
        MockPriceFeed secondFeed = new MockPriceFeed(250e8);
        StonkLend secondMarket =
            new StonkLend(address(secondStock), address(usdc), address(secondFeed), address(registry));
        _register(secondStock, address(secondFeed), secondMarket);
        address provider = makeAddr("provider");
        usdc.mint(provider, 20_000e6);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(10_000e6);
        usdc.approve(address(secondMarket), type(uint256).max);
        secondMarket.supply(10_000e6);
        vm.stopPrank();
        market.withdrawLiquidity(100_000e6);

        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(175e8);
        address liquidator = makeAddr("liquidator");
        vm.prank(liquidator);
        uint256 auctionId = market.startAuction(borrower, 1 ether);
        vm.warp(block.timestamp + market.auctionDuration());
        market.expireAuction(auctionId);

        assertGt(market.badDebt(), 0);
        assertEq(secondMarket.badDebt(), 0);
        assertEq(secondMarket.liquidityClaim(provider), 10_000e6);
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Recovery));
    }

    function testBoundedRecoveryRestoresProviderClaimAndActiveState() public {
        vm.startPrank(borrower);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        vm.stopPrank();
        feed.setPrice(1e8);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, 1_000e6);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 10 ether);
        market.buyAuction(auctionId, 10 ether);
        vm.stopPrank();

        uint256 outstanding = market.badDebt();
        usdc.mint(address(this), outstanding);
        usdc.approve(address(market), outstanding);
        vm.expectRevert(StonkLend.BadDebtRecoveryExceeded.selector);
        market.recoverBadDebt(outstanding + 1);
        market.recoverBadDebt(1);
        assertEq(market.badDebt(), outstanding - 1);
        vm.expectEmit(true, true, true, true, address(market));
        emit BadDebtRecovered(address(this), outstanding - 1, 0);
        market.recoverBadDebt(outstanding - 1);

        assertEq(market.badDebt(), 0);
        assertEq(market.totalBadDebtRecovered(), outstanding);
        assertEq(market.liquidityClaim(address(this)), 100_000e6);
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Active));
    }

    function testTwoMarketsRemainIndependentAcrossRiskAndRecoveryState() public {
        MockStockToken secondStock = new MockStockToken();
        MockPriceFeed secondFeed = new MockPriceFeed(100e8);
        StonkLend secondMarket =
            new StonkLend(address(secondStock), address(usdc), address(secondFeed), address(registry));
        _register(secondStock, address(secondFeed), secondMarket);
        address provider = makeAddr("multi-market-provider");
        address liquidator = makeAddr("multi-market-liquidator");
        usdc.mint(provider, 20_000e6);
        usdc.mint(liquidator, 1_000e6);
        secondStock.mint(borrower, 100 ether);

        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        usdc.approve(address(secondMarket), type(uint256).max);
        market.supply(10_000e6);
        secondMarket.supply(10_000e6);
        vm.stopPrank();
        market.withdrawLiquidity(100_000e6);

        vm.startPrank(borrower);
        secondStock.approve(address(secondMarket), type(uint256).max);
        market.deposit(10 ether);
        market.borrow(1_250e6);
        secondMarket.deposit(10 ether);
        secondMarket.borrow(500e6);
        vm.stopPrank();

        uint256 secondDebtBefore = secondMarket.debtWithInterest(borrower);
        uint256 secondClaimBefore = secondMarket.liquidityClaim(provider);
        uint256 secondRateBefore = secondMarket.currentBorrowRateBps();
        (,, uint256 secondPrincipalBefore,,,,) = secondMarket.getMarketPosition(borrower);
        assertGt(market.currentBorrowRateBps(), secondRateBefore);

        market.setMarketState(StonkLend.MarketState.Impaired, keccak256("isolated oracle issue"));
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Impaired));
        assertEq(uint8(secondMarket.marketState()), uint8(StonkLend.MarketState.Active));

        market.scheduleRiskParameter(StonkLend.RiskParameter.MaxLtvBps, 4_000, address(0));
        vm.warp(block.timestamp + market.governanceDelay());
        market.executeRiskParameter(StonkLend.RiskParameter.MaxLtvBps);
        secondFeed.setPrice(100e8);
        assertEq(market.maxLtvBps(), 4_000);
        assertEq(secondMarket.maxLtvBps(), 5_000);

        feed.setPrice(250e8);
        market.setMarketState(StonkLend.MarketState.Active);
        feed.setPrice(1e8);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, 10 ether);
        market.buyAuction(auctionId, 10 ether);
        vm.stopPrank();

        assertGt(market.badDebt(), 0);
        assertEq(secondMarket.badDebt(), 0);
        (,, uint256 secondPrincipalAfter,,,,) = secondMarket.getMarketPosition(borrower);
        assertEq(secondPrincipalAfter, secondPrincipalBefore);
        assertGt(secondMarket.debtWithInterest(borrower), secondDebtBefore);
        assertGt(secondMarket.liquidityClaim(provider), secondClaimBefore);
        assertEq(secondMarket.currentBorrowRateBps(), secondRateBefore);
        assertEq(uint8(secondMarket.marketState()), uint8(StonkLend.MarketState.Active));
    }
}

contract MutableTestFeed {
    int256 public answer;
    bool public invalid;

    constructor(int256 initialAnswer) {
        answer = initialAnswer;
    }

    function decimals() external pure returns (uint8) {
        return 8;
    }

    function setInvalid(bool value) external {
        invalid = value;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        int256 value = invalid ? int256(0) : answer;
        return (1, value, block.timestamp, block.timestamp, 1);
    }
}
