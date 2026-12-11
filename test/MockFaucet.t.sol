// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {MockFaucet} from "../src/sepolia/MockFaucet.sol";
import {MockStockToken} from "../src/sepolia/MockStockToken.sol";
import {MockUSDC} from "../src/sepolia/MockUSDC.sol";
import {Test} from "forge-std/Test.sol";

contract MockFaucetTest is Test {
    MockUSDC private usdc;
    MockStockToken private firstCollateral;
    MockStockToken private secondCollateral;
    MockFaucet private faucet;
    address private claimant = address(0xBEEF);

    function setUp() external {
        usdc = new MockUSDC();
        firstCollateral = new MockStockToken();
        secondCollateral = new MockStockToken();
        faucet = new MockFaucet(address(usdc), address(firstCollateral), address(secondCollateral));
        usdc.transferOwnership(address(faucet));
        firstCollateral.transferOwnership(address(faucet));
        secondCollateral.transferOwnership(address(faucet));
    }

    function testClaimMintsConfiguredAmounts() external {
        vm.prank(claimant);
        faucet.claim();

        assertEq(usdc.balanceOf(claimant), 25_000e6);
        assertEq(firstCollateral.balanceOf(claimant), 100 ether);
        assertEq(secondCollateral.balanceOf(claimant), 100 ether);
    }

    function testClaimIsRateLimited() external {
        vm.prank(claimant);
        faucet.claim();

        vm.expectRevert(abi.encodeWithSelector(MockFaucet.ClaimCooldown.selector, block.timestamp + 1 hours));
        vm.prank(claimant);
        faucet.claim();
    }
}
