// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {StonkLend} from "../src/StonkLend.sol";
import {MockStockToken} from "../src/MockStockToken.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";

contract StonkLendTest is Test {
    StonkLend public market;
    MockStockToken public stock;
    MockUSDC public usdc;
    MockPriceFeed public feed;

    address public borrower = makeAddr("borrower");
    address public other = makeAddr("other");

    function setUp() public {
        stock = new MockStockToken();
        usdc = new MockUSDC();
        feed = new MockPriceFeed(250e8);
        market = new StonkLend(address(stock), address(usdc), address(feed));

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
        market.withdraw(10 ether);
        vm.stopPrank();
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
        (uint256 collateral, uint256 value, uint256 principal, uint256 interest, uint256 debt, uint256 hf, uint256 capacity) =
            market.getMarketPosition(borrower);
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
}
