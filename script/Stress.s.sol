// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {MockStockToken} from "../src/sepolia/MockStockToken.sol";
import {MockPriceFeed} from "../src/sepolia/MockPriceFeed.sol";

/// @notice Stress scenario for the demo: an overnight price gap plus paused
/// collateral transfers. Run AFTER Deploy.s.sol, as the mock owner:
///   export SEPOLIA_RPC_URL=... PRIVATE_KEY=... \
///     FEED=0x... STOCK=0x...
///   forge script script/Stress.s.sol --rpc-url $SEPOLIA_RPC_URL \
///     --private-key $PRIVATE_KEY --broadcast
/// Drops mAAPL from $250 to $175 (-30%) and pauses mAAPL transfers. After
/// this, positions borrowed at their effective borrowing LTV become unsafe and collateral actions
/// are blocked while transfers are paused. Run script/Unstress.s.sol to
/// restore the price and unpause.
/// Testnet only.
contract Stress is Script {
    function run() external {
        MockPriceFeed feed = MockPriceFeed(vm.envAddress("FEED"));
        MockStockToken stock = MockStockToken(vm.envAddress("STOCK"));
        vm.startBroadcast();
        feed.setPrice(175e8);
        stock.pause();
        vm.stopBroadcast();
        console.log("Price dropped to $175 (-30%). mAAPL transfers PAUSED.");
        console.log("Borrowers at their effective borrowing LTV are now unsafe while collateral is paused.");
        console.log("Restore with script/Unstress.s.sol.");
    }
}
