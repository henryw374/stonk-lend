// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {StonkLend, AggregatorV3Interface} from "../src/StonkLend.sol";
import {MockStockToken} from "./MockStockToken.sol";
import {MockUSDC} from "./MockUSDC.sol";
import {MockPriceFeed} from "./MockPriceFeed.sol";
import {AssetDiscoveryRegistry} from "../src/AssetDiscoveryRegistry.sol";
import {StonkLendFactory} from "../src/StonkLendFactory.sol";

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
    StonkLendFactory public factory;

    address public borrower = makeAddr("borrower");
    address public other = makeAddr("other");

    uint256 internal constant INITIAL_PRICE = 250e8;
    uint256 internal constant AUCTION_PRICE = 175e8;
    uint256 internal constant RECOVERY_PRICE = 1e8;
    uint256 internal constant MARKET_LIQUIDITY = 100_000e6;
    uint256 internal constant STANDARD_COLLATERAL_AMOUNT = 10 ether;
    uint256 internal constant STANDARD_BORROW_AMOUNT = 500e6;
    uint256 internal constant INITIAL_STOCK_BALANCE = 100 ether;
    uint256 internal constant BORROWER_USDC_BALANCE = 10_000e6;
    uint256 internal constant SECOND_MARKET_PRICE = 100e8;
    uint256 internal constant ORACLE_REPLACEMENT_PRICE = 300e8;
    uint256 internal constant AUCTION_LIQUIDATOR_FUNDING = 2_000e6;
    uint256 internal constant RECOVERY_LIQUIDATOR_FUNDING = 1_000e6;

    function setUp() public {
        stock = new MockStockToken();
        usdc = new MockUSDC();
        feed = new MockPriceFeed(int256(INITIAL_PRICE));
        registry = new AssetDiscoveryRegistry(1, address(usdc));
        factory = new StonkLendFactory(address(new StonkLend()));
        market = StonkLend(factory.deployMarket(address(stock), address(usdc), address(feed), address(registry)));
        _register(stock, address(feed), market);

        usdc.mint(address(this), MARKET_LIQUIDITY);
        usdc.approve(address(market), type(uint256).max);
        market.fundMarket(MARKET_LIQUIDITY);

        stock.mint(borrower, INITIAL_STOCK_BALANCE);
        usdc.mint(borrower, BORROWER_USDC_BALANCE);
        vm.startPrank(borrower);
        stock.approve(address(market), type(uint256).max);
        usdc.approve(address(market), type(uint256).max);
        vm.stopPrank();
    }

    function _register(MockStockToken asset, address feed_, StonkLend market_) internal {
        registry.recordDiscovery(keccak256(abi.encode(address(asset))), address(asset), feed_, "asset", "asset", "uri");
        registry.attachMarket(address(asset), address(market_));
    }

    function _collateralValue(StonkLend market_, uint256 collateralAmount) internal view returns (uint256) {
        uint256 valueScale = 10 ** (uint256(market_.assetDecimals()) + market_.oracleDecimals() - usdc.decimals());
        return (collateralAmount * market_.price()) / valueScale;
    }

    function _maxBorrowable(StonkLend market_, uint256 collateralAmount) internal view returns (uint256) {
        return (_collateralValue(market_, collateralAmount) * market_.effectiveBorrowLtvBps(borrower)) / 10_000;
    }

    function testBorrowerLifecycleIsIsolatedToOneMarket() public {
        uint256 depositAmount = STANDARD_COLLATERAL_AMOUNT;
        uint256 borrowAmount = STANDARD_BORROW_AMOUNT;
        uint256 expectedCollateralValue = _collateralValue(market, depositAmount);
        uint256 expectedMaxBorrowable = _maxBorrowable(market, depositAmount);

        assertEq(address(market.eligibleAsset()), address(stock));
        assertEq(address(market.canonicalStablecoin()), address(usdc));
        assertEq(market.marketId(), keccak256(abi.encode(address(stock), address(usdc))));
        assertEq(market.collateralValue(borrower), 0);

        vm.startPrank(borrower);
        market.deposit(depositAmount);
        assertEq(market.collateralValue(borrower), expectedCollateralValue);
        assertEq(market.maxBorrowable(borrower), expectedMaxBorrowable);
        market.borrow(borrowAmount);
        assertEq(market.debtWithInterest(borrower), borrowAmount);
        vm.stopPrank();

        assertEq(market.collateralValue(other), 0);
        assertEq(market.debtWithInterest(other), 0);
    }

    function testGetBorrowersReturnsOnlyAddressesWithDepositedCollateral() public {
        stock.mint(other, INITIAL_STOCK_BALANCE);
        vm.prank(other);
        stock.approve(address(market), type(uint256).max);

        vm.prank(borrower);
        market.deposit(1 ether);
        vm.prank(other);
        market.deposit(2 ether);

        address[] memory borrowers = market.getBorrowers();
        assertEq(borrowers.length, 2);
        assertEq(borrowers[0], borrower);
        assertEq(borrowers[1], other);

        vm.prank(borrower);
        market.withdraw(1 ether);

        borrowers = market.getBorrowers();
        assertEq(borrowers.length, 1);
        assertEq(borrowers[0], other);
    }

    function testBorrowBoundaryAndUnsafeWithdrawalRevert() public {
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 successfulWithdrawal = 2 ether;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        vm.expectRevert(StonkLend.ExceedsEffectiveBorrowLTV.selector);
        market.borrow(maxBorrowable + 1);
        market.borrow(maxBorrowable);
        vm.expectRevert(StonkLend.WouldBreachLiquidationThreshold.selector);
        market.withdraw(3 ether);
        market.withdraw(successfulWithdrawal);
        vm.stopPrank();
        assertEq(stock.balanceOf(borrower), INITIAL_STOCK_BALANCE - STANDARD_COLLATERAL_AMOUNT + successfulWithdrawal);
    }

    function testSafetyMarginDefaultsAndCanBeUpdatedWithStrictEffectiveLtvFloor() public {
        assertEq(market.safetyMarginBps(borrower), 1_500);
        assertEq(market.effectiveBorrowLtvBps(borrower), 5_000);

        vm.prank(borrower);
        market.setSafetyMarginBps(2_500);
        assertEq(market.safetyMarginBps(borrower), 2_500);
        assertEq(market.effectiveBorrowLtvBps(borrower), 4_000);

        vm.prank(borrower);
        vm.expectRevert(StonkLend.InvalidMarketParameters.selector);
        market.setSafetyMarginBps(5_500);
    }

    function testGovernanceCanLowerThresholdWithoutRewritingInvalidSavedMargins() public {
        vm.prank(borrower);
        market.setSafetyMarginBps(5_000);

        market.scheduleRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps, 5_500, address(0));
        vm.warp(block.timestamp + market.governanceDelay());
        market.executeRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps);

        assertEq(market.safetyMarginBps(borrower), 5_000);
        assertEq(market.effectiveBorrowLtvBps(borrower), 500);
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        vm.expectRevert(StonkLend.ExceedsEffectiveBorrowLTV.selector);
        market.borrow(2_000e6);
        vm.stopPrank();
    }

    function testMaxSafeWithdrawalUsesExecutionTimeDebt() public {
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable / 2);
        vm.warp(block.timestamp + 1 days);
        market.withdraw(type(uint256).max);
        vm.stopPrank();

        assertLt(market.getCollateralBalance(borrower), STANDARD_COLLATERAL_AMOUNT);
        assertGe(market.healthFactor(borrower), 1e18);
    }

    function testMaxSafeWithdrawalUsesEffectiveBorrowLtv() public {
        vm.startPrank(borrower);
        market.setSafetyMarginBps(1_000);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(1_000e6);
        market.withdraw(type(uint256).max);
        vm.stopPrank();

        assertLt(market.getCollateralBalance(borrower), STANDARD_COLLATERAL_AMOUNT);
        assertLe(
            (market.debtWithInterest(borrower) * 10_000) / market.collateralValue(borrower),
            market.effectiveBorrowLtvBps(borrower)
        );
    }

    function testPartialAndFullRepaymentAndInterest() public {
        uint256 borrowAmount = 1_000e6;
        uint256 interestPayment = 50e6;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(borrowAmount);
        vm.warp(block.timestamp + market.YEAR());
        assertEq(market.pendingInterest(borrower), interestPayment);
        market.repay(interestPayment);
        assertEq(market.debtWithInterest(borrower), borrowAmount);
        uint256 expectedPartialRefund =
            (STANDARD_COLLATERAL_AMOUNT * interestPayment) / (borrowAmount + interestPayment);
        assertEq(stock.balanceOf(borrower), INITIAL_STOCK_BALANCE - STANDARD_COLLATERAL_AMOUNT + expectedPartialRefund);
        market.repay(borrowAmount);
        vm.stopPrank();
        feed.setPrice(int256(INITIAL_PRICE));
        assertEq(market.debtWithInterest(borrower), 0);
        assertEq(stock.balanceOf(borrower), INITIAL_STOCK_BALANCE);
    }

    function testRepayOnlyKeepsCollateralLocked() public {
        uint256 borrowAmount = 1_000e6;
        uint256 repayAmount = 250e6;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(borrowAmount);
        uint256 stockBalanceBefore = stock.balanceOf(borrower);
        market.repayOnly(repayAmount);
        vm.stopPrank();

        assertEq(stock.balanceOf(borrower), stockBalanceBefore);
        assertEq(market.getCollateralBalance(borrower), STANDARD_COLLATERAL_AMOUNT);
        assertEq(market.debtWithInterest(borrower), borrowAmount - repayAmount);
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
        assertEq(market.safetyMarginBps(borrower), 1_500);
        assertEq(market.effectiveBorrowLtvBps(borrower), 5_000);
        assertEq(market.liquidationThresholdBps(), 6_500);
        assertEq(market.annualInterestBps(), 500);
    }

    function testPausedCollateralBlocksRiskIncreasingActionsButAllowsRepayment() public {
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(STANDARD_BORROW_AMOUNT);
        vm.stopPrank();

        stock.pause();
        vm.startPrank(borrower);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        market.deposit(1 ether);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        market.borrow(1e6);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        market.withdraw(1 ether);
        market.repay(STANDARD_BORROW_AMOUNT);
        vm.stopPrank();
        assertEq(market.debtWithInterest(borrower), 0);
    }

    function testImpairedMarketBlocksNewExposureButPreservesRepayment() public {
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(STANDARD_BORROW_AMOUNT);
        vm.stopPrank();

        market.setMarketState(StonkLend.MarketState.Impaired);
        vm.startPrank(borrower);
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        market.borrow(1e6);
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        market.withdraw(1 ether);
        market.repay(STANDARD_BORROW_AMOUNT);
        vm.stopPrank();
        assertEq(market.debtWithInterest(borrower), 0);
    }

    function testGovernanceSchedulesAndActivatesBoundedRiskChangeAfterDelay() public {
        bytes32 actionId = market.scheduleRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps, 7_000, address(0));
        assertTrue(actionId != bytes32(0));
        (uint256 value, address targetOracle, uint256 eta, bool exists) =
            market.pendingRiskChanges(StonkLend.RiskParameter.LiquidationThresholdBps);
        assertEq(value, 7_000);
        assertEq(targetOracle, address(0));
        assertEq(eta, block.timestamp + market.governanceDelay());
        assertTrue(exists);

        vm.expectRevert(StonkLend.TimelockNotExpired.selector);
        market.executeRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps);
        vm.warp(eta);
        market.executeRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps);
        assertEq(market.liquidationThresholdBps(), 7_000);
        (,,, exists) = market.pendingRiskChanges(StonkLend.RiskParameter.LiquidationThresholdBps);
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
        market.scheduleRiskParameter(StonkLend.RiskParameter.Reserved0, 4_000, address(0));
        vm.expectRevert(StonkLend.NotRiskGovernance.selector);
        market.setMarketState(StonkLend.MarketState.Impaired, keccak256("oracle"));
        vm.stopPrank();
    }

    function testParameterBoundsAndEmergencyReason() public {
        vm.expectRevert(StonkLend.InvalidMarketParameters.selector);
        market.scheduleRiskParameter(StonkLend.RiskParameter.Reserved0, 9_000, address(0));
        vm.expectRevert(StonkLend.InvalidMarketParameters.selector);
        market.scheduleRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps, 1_000, address(0));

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
        MockPriceFeed secondFeed = new MockPriceFeed(int256(SECOND_MARKET_PRICE));
        StonkLend secondMarket = StonkLend(
            factory.deployMarket(address(secondStock), address(usdc), address(secondFeed), address(registry))
        );
        _register(secondStock, address(secondFeed), secondMarket);

        market.scheduleRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps, 7_000, address(0));
        vm.warp(block.timestamp + market.governanceDelay());
        market.executeRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps);

        assertEq(market.liquidationThresholdBps(), 7_000);
        assertEq(secondMarket.liquidationThresholdBps(), 6_500);
        assertEq(uint8(secondMarket.marketState()), uint8(StonkLend.MarketState.Active));
    }

    function testOracleReplacementIsTimelockedAndUpdatesMarketFeed() public {
        MockPriceFeed replacement = new MockPriceFeed(int256(ORACLE_REPLACEMENT_PRICE));
        market.scheduleRiskParameter(StonkLend.RiskParameter.Oracle, 0, address(replacement));
        vm.warp(block.timestamp + market.governanceDelay());
        replacement.setPrice(int256(ORACLE_REPLACEMENT_PRICE));
        market.executeRiskParameter(StonkLend.RiskParameter.Oracle);
        assertEq(address(market.oracle()), address(replacement));
        assertEq(market.price(), ORACLE_REPLACEMENT_PRICE);
    }

    function testLiquidityProviderClaimAndWithdrawal() public {
        address provider = makeAddr("provider");
        uint256 suppliedAmount = 1_000e6;
        uint256 withdrawalAmount = 400e6;
        usdc.mint(provider, suppliedAmount);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(suppliedAmount);
        vm.stopPrank();

        assertEq(market.balanceOf(provider), suppliedAmount);
        assertEq(market.liquidityClaim(provider), suppliedAmount);
        assertEq(market.availableWithdrawal(provider), suppliedAmount);

        vm.prank(provider);
        market.withdrawLiquidity(withdrawalAmount);
        assertEq(market.liquidityClaim(provider), suppliedAmount - withdrawalAmount);
        assertEq(usdc.balanceOf(provider), withdrawalAmount);
    }

    function testDepositQueuesBorrowAndLaterLiquidityMatchesIt() public {
        market.withdrawLiquidity(MARKET_LIQUIDITY);
        vm.startPrank(borrower);
        market.depositAndBorrow(STANDARD_COLLATERAL_AMOUNT, type(uint256).max);
        vm.stopPrank();

        uint256 pending = market.pendingBorrow(borrower);
        assertGt(pending, 0);
        assertEq(market.debtWithInterest(borrower), 0);

        feed.setPrice(200e8);
        uint256 currentCapacity = market.maxBorrowable(borrower);
        assertLt(currentCapacity, pending);

        address provider = makeAddr("pending-provider");
        usdc.mint(provider, pending);
        vm.startPrank(provider);
        usdc.approve(address(market), pending);
        market.supply(pending);
        vm.stopPrank();

        assertEq(market.pendingBorrow(borrower), 0);
        assertEq(market.debtWithInterest(borrower), currentCapacity);
        assertLe(market.debtWithInterest(borrower), market.collateralValue(borrower) * market.effectiveBorrowLtvBps(borrower) / 10_000);
    }

    function testLoweringSafetyMarginIncreasesPendingBorrowRequest() public {
        market.withdrawLiquidity(MARKET_LIQUIDITY);
        vm.startPrank(borrower);
        market.depositAndBorrow(STANDARD_COLLATERAL_AMOUNT, type(uint256).max);
        vm.stopPrank();

        uint256 initialPending = market.pendingBorrow(borrower);
        vm.prank(borrower);
        market.setSafetyMarginBps(500);

        uint256 increasedCapacity = market.maxBorrowable(borrower);
        assertGt(increasedCapacity, initialPending);
        assertEq(market.pendingBorrow(borrower), increasedCapacity);
        assertEq(market.totalPendingBorrow(), increasedCapacity);
    }

    function testPreviewDepositBorrowSplitsImmediateAndPendingCapacity() public {
        market.withdrawLiquidity(MARKET_LIQUIDITY);
        uint256 availableLiquidity = 100e6;
        usdc.mint(address(this), availableLiquidity);
        market.fundMarket(availableLiquidity);

        (uint256 capacity, uint256 fundedNow, uint256 pendingAfter) =
            market.previewDepositBorrow(borrower, STANDARD_COLLATERAL_AMOUNT);

        assertGt(capacity, availableLiquidity);
        assertEq(fundedNow, availableLiquidity);
        assertEq(pendingAfter, capacity - availableLiquidity);
    }

    function testRepaymentMatchesNextPendingBorrower() public {
        address secondBorrower = makeAddr("second-borrower");
        market.withdrawLiquidity(MARKET_LIQUIDITY - STANDARD_BORROW_AMOUNT);
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(STANDARD_BORROW_AMOUNT);
        vm.stopPrank();
        stock.mint(secondBorrower, INITIAL_STOCK_BALANCE);
        usdc.mint(secondBorrower, BORROWER_USDC_BALANCE);
        vm.startPrank(secondBorrower);
        stock.approve(address(market), type(uint256).max);
        usdc.approve(address(market), type(uint256).max);
        market.depositAndBorrow(STANDARD_COLLATERAL_AMOUNT, type(uint256).max);
        vm.stopPrank();

        vm.prank(borrower);
        market.repay(STANDARD_BORROW_AMOUNT);

        assertEq(market.pendingBorrow(secondBorrower), _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT) - STANDARD_BORROW_AMOUNT);
        assertEq(market.debtWithInterest(secondBorrower), STANDARD_BORROW_AMOUNT);
    }

    function testUtilizationRateSnapshotChangesWithBorrowing() public {
        uint256 withdrawnLiquidity = MARKET_LIQUIDITY - 1_000e6;
        uint256 borrowAmount = 1_000e6;
        market.withdrawLiquidity(withdrawnLiquidity);
        assertEq(market.utilizationBps(), 0);
        assertEq(market.currentBorrowRateBps(), 500);

        vm.prank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        vm.prank(borrower);
        market.borrow(borrowAmount);

        assertGt(market.utilizationBps(), 0);
        assertGt(market.currentBorrowRateBps(), 500);
        (uint256 utilization, uint256 rate, uint256 timestamp) = market.rateSnapshot();
        assertEq(utilization, market.utilizationBps());
        assertEq(rate, market.currentBorrowRateBps());
        assertEq(timestamp, block.timestamp);
    }

    function testBorrowerInterestAndProviderClaimReconcile() public {
        address provider = makeAddr("provider");
        uint256 suppliedAmount = 10_000e6;
        uint256 borrowAmount = 1_000e6;
        usdc.mint(provider, 2 * suppliedAmount);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(suppliedAmount);
        vm.stopPrank();

        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(borrowAmount);
        uint256 claimBefore = market.liquidityClaim(provider);
        vm.warp(block.timestamp + market.YEAR());
        uint256 debt = market.debtWithInterest(borrower);
        vm.stopPrank();

        assertGt(debt, borrowAmount);
        assertGt(market.liquidityClaim(provider), claimBefore);
        assertEq(market.totalAssets(), market.cashLiquidity() + debt);
    }

    function testLiquidityWithdrawalCannotExceedAvailableCash() public {
        uint256 suppliedAmount = 1_000e6;
        uint256 borrowAmount = 1_000e6;
        market.withdrawLiquidity(MARKET_LIQUIDITY);
        address provider = makeAddr("provider");
        usdc.mint(provider, suppliedAmount);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(suppliedAmount);
        vm.stopPrank();

        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(borrowAmount);
        vm.stopPrank();

        assertEq(market.availableWithdrawal(provider), 0);
        vm.prank(provider);
        vm.expectRevert(StonkLend.InsufficientLiquidity.selector);
        market.withdrawLiquidity(1);
    }

    function testStaleOracleImpairmentIsObservableAndRequiresRecovery() public {
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(STANDARD_BORROW_AMOUNT);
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

        feed.setPrice(int256(INITIAL_PRICE));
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
        MutableTestFeed invalidatingFeed = new MutableTestFeed(int256(INITIAL_PRICE));
        MockStockToken secondStock = new MockStockToken();
        StonkLend secondMarket = StonkLend(
            factory.deployMarket(address(secondStock), address(usdc), address(invalidatingFeed), address(registry))
        );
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
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        vm.prank(borrower);
        market.borrow(STANDARD_BORROW_AMOUNT);

        vm.expectRevert(StonkLend.PositionHealthy.selector);
        market.startAuction(borrower, 1 ether);
    }

    function testDutchAuctionProgressesAndSupportsPartialFill() public {
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 auctionCollateral = STANDARD_COLLATERAL_AMOUNT;
        uint256 partialFill = 1 ether;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable);
        vm.stopPrank();
        feed.setPrice(int256(AUCTION_PRICE));

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, AUCTION_LIQUIDATOR_FUNDING);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, auctionCollateral);
        (,,,, uint256 startPrice,,,, uint256 currentPrice,) = market.getAuction(auctionId);
        assertEq(startPrice, AUCTION_PRICE);
        assertEq(currentPrice, AUCTION_PRICE);
        vm.warp(block.timestamp + market.auctionDuration() / 2);
        assertLt(market.auctionPrice(auctionId), startPrice);
        vm.stopPrank();
        feed.setPrice(int256(AUCTION_PRICE));
        vm.startPrank(liquidator);
        uint256 collateralBefore = stock.balanceOf(liquidator);
        uint256 debtBefore = market.debtWithInterest(borrower);
        market.buyAuction(auctionId, partialFill);
        vm.stopPrank();

        assertGt(stock.balanceOf(liquidator), collateralBefore);
        assertLt(market.debtWithInterest(borrower), debtBefore);
        assertEq(market.getCollateralBalance(borrower), auctionCollateral - partialFill);
    }

    function testDutchAuctionFullFillCannotExceedDebtAndEmitsSettlement() public {
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 auctionCollateral = STANDARD_COLLATERAL_AMOUNT;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable);
        vm.stopPrank();
        feed.setPrice(int256(AUCTION_PRICE));

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, AUCTION_LIQUIDATOR_FUNDING);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, auctionCollateral);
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
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 auctionCollateral = STANDARD_COLLATERAL_AMOUNT;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable);
        vm.stopPrank();
        feed.setPrice(int256(AUCTION_PRICE));

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, AUCTION_LIQUIDATOR_FUNDING);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, auctionCollateral);
        uint256 collateralBefore = market.getCollateralBalance(borrower);
        vm.expectRevert(StonkLend.AuctionBoundsExceeded.selector);
        market.buyAuction(auctionId, auctionCollateral);
        vm.stopPrank();

        assertEq(market.getCollateralBalance(borrower), collateralBefore);
    }

    function testExpiredAuctionCannotSettle() public {
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 auctionCollateral = 1 ether;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable);
        vm.stopPrank();
        feed.setPrice(int256(AUCTION_PRICE));

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, AUCTION_LIQUIDATOR_FUNDING);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, auctionCollateral);
        vm.warp(block.timestamp + market.auctionDuration());
        vm.expectRevert(StonkLend.AuctionHasExpired.selector);
        market.buyAuction(auctionId, auctionCollateral);
        vm.stopPrank();

        market.expireAuction(auctionId);
        (,,,,,,,,, bool active) = market.getAuction(auctionId);
        assertFalse(active);
        assertEq(market.getCollateralBalance(borrower), 0);
        usdc.mint(address(this), market.badDebt());
        market.recoverBadDebt(market.badDebt());
        feed.setPrice(int256(AUCTION_PRICE));
        market.recoverMarket();
        vm.expectRevert(StonkLend.ZeroAmount.selector);
        vm.prank(borrower);
        market.withdraw(1);
    }

    function testImpairedMarketBlocksAuctionSettlementAtomically() public {
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 auctionCollateral = 1 ether;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable);
        vm.stopPrank();
        feed.setPrice(int256(AUCTION_PRICE));

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, AUCTION_LIQUIDATOR_FUNDING);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, auctionCollateral);
        vm.stopPrank();

        stock.pause();
        uint256 collateralBefore = market.getCollateralBalance(borrower);
        uint256 debtBefore = market.debtWithInterest(borrower);
        vm.prank(liquidator);
        vm.expectRevert(StonkLend.AuctionSettlementBlocked.selector);
        market.buyAuction(auctionId, auctionCollateral);
        assertEq(market.getCollateralBalance(borrower), collateralBefore);
        assertEq(market.debtWithInterest(borrower), debtBefore);
    }

    function testAuctionShortfallRecordsMarketLocalBadDebtAndEntersRecovery() public {
        address provider = makeAddr("provider");
        uint256 providerSupply = 10_000e6;
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 auctionCollateral = STANDARD_COLLATERAL_AMOUNT;
        usdc.mint(provider, providerSupply);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(providerSupply);
        vm.stopPrank();
        market.withdrawLiquidity(MARKET_LIQUIDITY);

        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable);
        vm.stopPrank();
        feed.setPrice(int256(RECOVERY_PRICE));
        uint256 expectedBadDebt = maxBorrowable - _collateralValue(market, auctionCollateral);

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, RECOVERY_LIQUIDATOR_FUNDING);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, auctionCollateral);
        market.buyAuction(auctionId, auctionCollateral);
        vm.stopPrank();

        assertEq(market.debtWithInterest(borrower), 0);
        assertEq(market.badDebt(), expectedBadDebt);
        assertEq(market.totalBadDebtRecorded(), expectedBadDebt);
        assertEq(market.liquidityClaim(provider), providerSupply - expectedBadDebt);
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Recovery));
        (uint256 outstanding,, StonkLend.MarketState state) = market.badDebtRecoveryStatus();
        assertEq(outstanding, expectedBadDebt);
        assertEq(uint8(state), uint8(StonkLend.MarketState.Recovery));
    }

    function testAuctionExpiryRecordsShortfallWithoutSocializingOtherMarket() public {
        MockStockToken secondStock = new MockStockToken();
        MockPriceFeed secondFeed = new MockPriceFeed(int256(INITIAL_PRICE));
        StonkLend secondMarket = StonkLend(
            factory.deployMarket(address(secondStock), address(usdc), address(secondFeed), address(registry))
        );
        _register(secondStock, address(secondFeed), secondMarket);
        address provider = makeAddr("provider");
        uint256 providerSupplyPerMarket = 10_000e6;
        usdc.mint(provider, 2 * providerSupplyPerMarket);
        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        market.supply(providerSupplyPerMarket);
        usdc.approve(address(secondMarket), type(uint256).max);
        secondMarket.supply(providerSupplyPerMarket);
        vm.stopPrank();
        market.withdrawLiquidity(MARKET_LIQUIDITY);

        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(_maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT));
        vm.stopPrank();
        feed.setPrice(int256(AUCTION_PRICE));
        address liquidator = makeAddr("liquidator");
        vm.prank(liquidator);
        uint256 auctionId = market.startAuction(borrower, 1 ether);
        vm.warp(block.timestamp + market.auctionDuration());
        market.expireAuction(auctionId);

        assertGt(market.badDebt(), 0);
        assertEq(secondMarket.badDebt(), 0);
        assertEq(secondMarket.liquidityClaim(provider), providerSupplyPerMarket);
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Recovery));
    }

    function testBoundedRecoveryRestoresProviderClaimAndActiveState() public {
        uint256 maxBorrowable = _maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT);
        uint256 auctionCollateral = STANDARD_COLLATERAL_AMOUNT;
        vm.startPrank(borrower);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(maxBorrowable);
        vm.stopPrank();
        feed.setPrice(int256(RECOVERY_PRICE));

        address liquidator = makeAddr("liquidator");
        usdc.mint(liquidator, RECOVERY_LIQUIDATOR_FUNDING);
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, auctionCollateral);
        market.buyAuction(auctionId, auctionCollateral);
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
        assertEq(market.liquidityClaim(address(this)), MARKET_LIQUIDITY);
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Active));
    }

    function testTwoMarketsRemainIndependentAcrossRiskAndRecoveryState() public {
        MockStockToken secondStock = new MockStockToken();
        MockPriceFeed secondFeed = new MockPriceFeed(int256(SECOND_MARKET_PRICE));
        StonkLend secondMarket = StonkLend(
            factory.deployMarket(address(secondStock), address(usdc), address(secondFeed), address(registry))
        );
        _register(secondStock, address(secondFeed), secondMarket);
        address provider = makeAddr("multi-market-provider");
        address liquidator = makeAddr("multi-market-liquidator");
        uint256 providerSupplyPerMarket = 10_000e6;
        uint256 liquidatorFunding = 1_000e6;
        usdc.mint(provider, 2 * providerSupplyPerMarket);
        usdc.mint(liquidator, liquidatorFunding);
        secondStock.mint(borrower, INITIAL_STOCK_BALANCE);

        vm.startPrank(provider);
        usdc.approve(address(market), type(uint256).max);
        usdc.approve(address(secondMarket), type(uint256).max);
        market.supply(providerSupplyPerMarket);
        secondMarket.supply(providerSupplyPerMarket);
        vm.stopPrank();
        market.withdrawLiquidity(MARKET_LIQUIDITY);

        vm.startPrank(borrower);
        secondStock.approve(address(secondMarket), type(uint256).max);
        market.deposit(STANDARD_COLLATERAL_AMOUNT);
        market.borrow(_maxBorrowable(market, STANDARD_COLLATERAL_AMOUNT));
        secondMarket.deposit(STANDARD_COLLATERAL_AMOUNT);
        secondMarket.borrow(STANDARD_BORROW_AMOUNT);
        vm.stopPrank();

        uint256 secondDebtBefore = secondMarket.debtWithInterest(borrower);
        uint256 secondClaimBefore = secondMarket.liquidityClaim(provider);
        uint256 secondRateBefore = secondMarket.currentBorrowRateBps();
        (,, uint256 secondPrincipalBefore,,,,) = secondMarket.getMarketPosition(borrower);
        assertGt(market.currentBorrowRateBps(), secondRateBefore);

        market.setMarketState(StonkLend.MarketState.Impaired, keccak256("isolated oracle issue"));
        assertEq(uint8(market.marketState()), uint8(StonkLend.MarketState.Impaired));
        assertEq(uint8(secondMarket.marketState()), uint8(StonkLend.MarketState.Active));

        market.scheduleRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps, 7_000, address(0));
        vm.warp(block.timestamp + market.governanceDelay());
        market.executeRiskParameter(StonkLend.RiskParameter.LiquidationThresholdBps);
        secondFeed.setPrice(int256(SECOND_MARKET_PRICE));
        assertEq(market.liquidationThresholdBps(), 7_000);
        assertEq(secondMarket.liquidationThresholdBps(), 6_500);

        feed.setPrice(int256(INITIAL_PRICE));
        market.setMarketState(StonkLend.MarketState.Active);
        feed.setPrice(int256(RECOVERY_PRICE));
        vm.startPrank(liquidator);
        usdc.approve(address(market), type(uint256).max);
        uint256 auctionId = market.startAuction(borrower, STANDARD_COLLATERAL_AMOUNT);
        market.buyAuction(auctionId, STANDARD_COLLATERAL_AMOUNT);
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

    function testStaleFeedAllowsMarketActivationAndImpairsOnUse() public {
        MockStockToken staleStock = new MockStockToken();
        MockPriceFeed staleFeed = new MockPriceFeed(150e8);
        registry.setFactory(address(factory));
        registry.recordDiscovery(
            keccak256("coinbase:stale"), address(staleStock), address(staleFeed), "STALE", "Stale Stock", "uri"
        );
        vm.warp(block.timestamp + 73 hours);

        vm.prank(other);
        StonkLend staleMarket = StonkLend(registry.activateMarket(address(staleStock)));
        assertEq(uint8(staleMarket.marketState()), uint8(StonkLend.MarketState.Active));

        staleStock.mint(borrower, 10 ether);
        vm.startPrank(borrower);
        staleStock.approve(address(staleMarket), 10 ether);
        vm.expectRevert(StonkLend.MarketNotActive.selector);
        staleMarket.deposit(1 ether);
        vm.stopPrank();

        staleMarket.refreshMarketState();
        assertEq(uint8(staleMarket.marketState()), uint8(StonkLend.MarketState.Impaired));
        assertEq(uint8(staleMarket.impairmentReason()), uint8(StonkLend.ImpairmentReason.StaleOracle));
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
