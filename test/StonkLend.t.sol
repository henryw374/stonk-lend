// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {StonkLend} from "../src/StonkLend.sol";
import {MockStockToken} from "../src/MockStockToken.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";

/// @notice Tests for StonkLend. Numbers used throughout:
///   - mAAPL price starts at $250 (250e8, 8 decimals)
///   - 10 mAAPL deposited  == $2,500 collateral value == 2_500e6 USDC
///   - max borrow at 50% LTV == $1,250 == 1_250e6 USDC
///   - liquidation threshold 65%: position liquidatable when debt > 65% of value
contract StonkLendTest is Test {
    StonkLend public lend;
    MockStockToken public stock;
    MockUSDC public usdc;
    MockPriceFeed public feed;

    address public user1 = makeAddr("user1");
    address public liquidator = makeAddr("liquidator");

    uint256 public constant PRICE_250 = 250e8;
    uint256 public constant PRICE_175 = 175e8; // -30% overnight gap

    function setUp() public {
        feed = new MockPriceFeed(int256(PRICE_250));
        stock = new MockStockToken();
        usdc = new MockUSDC();
        lend = new StonkLend(address(stock), address(usdc), address(feed));

        // Fund the lending pool with 100,000 mock USDC via fundPool().
        usdc.mint(address(this), 100_000e6);
        usdc.approve(address(lend), 100_000e6);
        lend.fundPool(100_000e6);

        stock.mint(user1, 100 ether);
        usdc.mint(user1, 10_000e6);
        usdc.mint(liquidator, 10_000e6);

        vm.startPrank(user1);
        stock.approve(address(lend), type(uint256).max);
        usdc.approve(address(lend), type(uint256).max);
        vm.stopPrank();

        vm.startPrank(liquidator);
        usdc.approve(address(lend), type(uint256).max);
        vm.stopPrank();
    }

    function _depositBorrow(address user, uint256 collateralAmount, uint256 borrowAmount) internal {
        vm.startPrank(user);
        lend.deposit(collateralAmount);
        lend.borrow(borrowAmount);
        vm.stopPrank();
    }

    // ---- Happy path ----

    function testHappyPathDepositBorrowRepayWithdraw() public {
        vm.startPrank(user1);
        lend.deposit(10 ether);
        assertEq(lend.collateralValue(user1), 2_500e6, "10 mAAPL @ $250 == $2,500");
        assertEq(lend.maxBorrowable(user1), 1_250e6, "max borrow is 50% LTV");

        lend.borrow(500e6);
        assertEq(usdc.balanceOf(user1), 10_500e6, "borrowed 500 USDC");
        assertEq(lend.debtWithInterest(user1), 500e6);

        // 30 days at 5% APR on 500 USDC:
        // 500e6 * 500 * 30 days / (10_000 * 365 days) = 2,054,794 (floored)
        vm.warp(block.timestamp + 30 days);
        assertEq(lend.pendingInterest(user1), 2_054_794, "30 days interest");
        assertEq(lend.debtWithInterest(user1), 502_054_794);

        vm.stopPrank();
        feed.setPrice(int256(PRICE_250));
        vm.startPrank(user1);
        lend.repay(502_054_794);
        assertEq(lend.debtWithInterest(user1), 0, "fully repaid");
        assertEq(lend.healthFactor(user1), type(uint256).max, "no debt: infinite health");

        lend.withdraw(10 ether);
        vm.stopPrank();

        assertEq(stock.balanceOf(user1), 100 ether, "all collateral back");
        assertEq(usdc.balanceOf(user1), 10_000e6 - 2_054_794, "only interest paid as cost");
    }

    // ---- Limits ----

    function testBorrowAboveMaxLTVReverts() public {
        vm.startPrank(user1);
        lend.deposit(10 ether);
        vm.expectRevert(StonkLend.ExceedsMaxLTV.selector);
        lend.borrow(1_250e6 + 1);
        // Exactly at the 50% limit works.
        lend.borrow(1_250e6);
        vm.stopPrank();
        assertEq(lend.debtWithInterest(user1), 1_250e6);
    }

    function testBorrowWithNoCollateralReverts() public {
        vm.startPrank(user1);
        vm.expectRevert(StonkLend.ExceedsMaxLTV.selector);
        lend.borrow(1e6);
        vm.stopPrank();
    }

    function testWithdrawBreachingThresholdReverts() public {
        _depositBorrow(user1, 10 ether, 1_250e6);
        // Debt $1,250 needs remaining value >= 1250 / 0.65 == $1,923.08,
        // i.e. at most ~2.3 mAAPL may leave. Withdrawing 3 breaks it.
        vm.startPrank(user1);
        vm.expectRevert(StonkLend.WouldBreachLiquidationThreshold.selector);
        lend.withdraw(3 ether);
        // Withdrawing 2 leaves 8 mAAPL == $2,000, 65% of which is $1,300 >= $1,250.
        lend.withdraw(2 ether);
        vm.stopPrank();
        assertEq(stock.balanceOf(user1), 92 ether);
    }

    function testInsufficientPoolLiquidityReverts() public {
        StonkLend emptyLend = new StonkLend(address(stock), address(usdc), address(feed));
        vm.startPrank(user1);
        stock.approve(address(emptyLend), type(uint256).max);
        emptyLend.deposit(10 ether);
        vm.expectRevert(StonkLend.InsufficientLiquidity.selector);
        emptyLend.borrow(100e6);
        vm.stopPrank();
    }

    function testOwnerCanWithdrawUSDCToRecipient() public {
        address recipient = makeAddr("poolRecipient");

        lend.withdrawUSDC(recipient, 250e6);

        assertEq(usdc.balanceOf(recipient), 250e6);
        assertEq(usdc.balanceOf(address(lend)), 99_750e6);
    }

    function testNonOwnerCannotWithdrawUSDC() public {
        vm.startPrank(user1);
        vm.expectRevert();
        lend.withdrawUSDC(user1, 1e6);
        vm.stopPrank();
    }

    // ---- Interest ----

    function testInterestAccruesExactlyOneYear() public {
        _depositBorrow(user1, 10 ether, 1_000e6);
        vm.warp(block.timestamp + 365 days);
        // 5% of 1,000 USDC over exactly one year == 50 USDC.
        assertEq(lend.debtWithInterest(user1), 1_050e6);
        vm.prank(user1);
        lend.repay(1_050e6);
        assertEq(lend.debtWithInterest(user1), 0);
    }

    function testPartialRepayPaysInterestFirst() public {
        _depositBorrow(user1, 10 ether, 1_000e6);
        vm.warp(block.timestamp + 365 days); // owes 1,050 USDC (50 interest)
        vm.startPrank(user1);
        lend.repay(50e6); // covers the interest only
        vm.stopPrank();
        feed.setPrice(int256(PRICE_250));
        (uint256 coll, uint256 principal, uint256 interest, uint256 hf) = lend.getPosition(user1);
        assertEq(coll, 2_500e6);
        assertEq(principal, 1_000e6, "principal untouched");
        assertEq(interest, 0, "interest cleared");
        assertGt(hf, 1e18, "still healthy");
    }

    function testOverpaymentReverts() public {
        _depositBorrow(user1, 10 ether, 100e6);
        vm.startPrank(user1);
        vm.expectRevert(StonkLend.Overpayment.selector);
        lend.repay(101e6);
        vm.stopPrank();
    }

    // ---- Liquidation: the overnight gap ----

    function testLiquidationAfterOvernightGap() public {
        _depositBorrow(user1, 10 ether, 1_250e6);
        assertGt(lend.healthFactor(user1), 1e18, "healthy at $250");

        // Liquidating a healthy position reverts.
        vm.startPrank(liquidator);
        vm.expectRevert(StonkLend.PositionHealthy.selector);
        lend.liquidate(user1, 100e6);
        vm.stopPrank();

        // Overnight gap: stock falls 30%, $250 -> $175.
        feed.setPrice(int256(PRICE_175));
        // Health factor: $1,750 * 0.65 / $1,250 == 0.91
        assertEq(lend.healthFactor(user1), 910_000_000_000_000_000, "HF 0.91 after gap");
        assertLt(lend.healthFactor(user1), 1e18, "liquidatable");

        // Liquidator repays 500 USDC and receives collateral at a 5% discount:
        // 500 USD / $175 == 2.857142... mAAPL, * 1.05 == exactly 3 mAAPL.
        vm.prank(liquidator);
        lend.liquidate(user1, 500e6);

        assertEq(stock.balanceOf(liquidator), 3 ether, "liquidator got 3 mAAPL at 5% discount");
        assertEq(lend.debtWithInterest(user1), 750e6, "user debt fell by 500");
        assertEq(lend.getCollateralBalance(user1, address(stock)), 7 ether, "user kept 7 mAAPL");
        assertEq(lend.collateralValue(user1), 1_225e6, "user kept $1,225 of collateral");
    }

    // ---- Paused collateral transfers ----

    function testPausedTransfersBlockEverythingExceptRepay() public {
        _depositBorrow(user1, 10 ether, 500e6);
        stock.pause();

        vm.startPrank(user1);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        lend.deposit(1 ether);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        lend.borrow(1e6);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        lend.withdraw(1 ether);
        // Repay still works while paused: it only moves USDC.
        lend.repay(500e6);
        vm.stopPrank();
        assertEq(lend.debtWithInterest(user1), 0, "repaid while paused");

        stock.unpause();
        vm.startPrank(user1);
        lend.deposit(1 ether); // works again
        lend.withdraw(1 ether);
        vm.stopPrank();
    }

    function testPausedTransfersBlockLiquidation() public {
        _depositBorrow(user1, 10 ether, 1_250e6);
        feed.setPrice(int256(PRICE_175)); // unhealthy
        stock.pause();

        vm.startPrank(liquidator);
        vm.expectRevert(StonkLend.CollateralTransfersPaused.selector);
        lend.liquidate(user1, 500e6);
        vm.stopPrank();

        // Unpause and the same liquidation goes through. This is the modelled
        // risk: while transfers are paused, nobody can be liquidated.
        stock.unpause();
        vm.prank(liquidator);
        lend.liquidate(user1, 500e6);
        assertEq(stock.balanceOf(liquidator), 3 ether);
    }

    // ---- Decimal handling ----

    function testDecimalMath() public {
        // 1 mAAPL (18dp) at $250 (8dp feed) == $250 == 250e6 USDC (6dp).
        vm.prank(user1);
        lend.deposit(1 ether);
        assertEq(lend.collateralValue(user1), 250e6);
        assertEq(lend.maxBorrowable(user1), 125e6, "50% of $250");
        assertEq(lend.healthFactor(user1), type(uint256).max, "no debt yet");
        assertEq(lend.liquidationPrice(user1), 0, "no debt: no liquidation price");

        // Borrow the max ($125) and check the liquidation price:
        // HF == 1 when 1 * P * 0.65 == $125 -> P == $192.30769230 (8dp).
        vm.prank(user1);
        lend.borrow(125e6);
        assertEq(lend.liquidationPrice(user1), 19_230_769_230, "liquidation price $192.31");
    }

    function testBasketAggregatesRegisteredCollateral() public {
        MockPriceFeed secondFeed = new MockPriceFeed(100e8);
        MockStockToken secondStock = new MockStockToken();
        lend.registerCollateral(address(secondStock), address(secondFeed), 1 hours);

        secondStock.mint(user1, 10 ether);
        vm.startPrank(user1);
        secondStock.approve(address(lend), type(uint256).max);
        lend.deposit(address(secondStock), 10 ether);
        lend.deposit(10 ether);
        assertEq(lend.collateralValue(user1), 3_500e6, "basket value is combined");
        assertEq(lend.maxBorrowable(user1), 1_750e6, "LTV uses combined basket value");
        lend.borrow(1_750e6);
        vm.stopPrank();
    }

    function testBasketLiquidationSeizesCollateralProRata() public {
        MockPriceFeed secondFeed = new MockPriceFeed(100e8);
        MockStockToken secondStock = new MockStockToken();
        lend.registerCollateral(address(secondStock), address(secondFeed), 1 hours);
        secondStock.mint(user1, 10 ether);

        vm.startPrank(user1);
        stock.approve(address(lend), type(uint256).max);
        secondStock.approve(address(lend), type(uint256).max);
        lend.deposit(address(stock), 10 ether);
        lend.deposit(address(secondStock), 10 ether);
        lend.borrow(1_750e6);
        vm.stopPrank();

        feed.setPrice(100e8);
        secondFeed.setPrice(40e8);
        assertLt(lend.healthFactor(user1), 1e18, "basket is unhealthy");

        vm.prank(liquidator);
        lend.liquidate(user1, 500e6);

        assertEq(stock.balanceOf(liquidator), 3.75 ether, "first asset seized pro rata");
        assertEq(secondStock.balanceOf(liquidator), 3.75 ether, "second asset seized pro rata");
        assertEq(lend.getCollateralBalance(user1, address(stock)), 6.25 ether);
        assertEq(lend.getCollateralBalance(user1, address(secondStock)), 6.25 ether);
    }

    function testFuzzBorrowWithinLTVAlwaysHealthy(uint256 collateralAmount) public {
        collateralAmount = bound(collateralAmount, 1 ether, 100 ether);
        stock.mint(user1, collateralAmount);
        vm.startPrank(user1);
        lend.deposit(collateralAmount);
        uint256 maxBorrow = lend.maxBorrowable(user1);
        lend.borrow(maxBorrow);
        vm.stopPrank();
        // At exactly 50% LTV the health factor is 0.65 / 0.50 == 1.3.
        assertGe(lend.healthFactor(user1), 1.29e18, "borrowing the max stays healthy");
    }
}
