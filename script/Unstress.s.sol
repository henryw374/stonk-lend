// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {MockStockToken} from "../src/sepolia/MockStockToken.sol";
import {MockPriceFeed} from "../src/sepolia/MockPriceFeed.sol";

/// @notice Undo script/Stress.s.sol: restore mAAPL to $250 and unpause
/// transfers. Same env vars as Stress.s.sol (FEED, STOCK). Testnet only.
contract Unstress is Script {
    function run() external {
        MockPriceFeed feed = MockPriceFeed(vm.envAddress("FEED"));
        MockStockToken stock = MockStockToken(vm.envAddress("STOCK"));
        vm.startBroadcast();
        feed.setPrice(250e8);
        stock.unpause();
        vm.stopBroadcast();
        console.log("Price restored to $250. mAAPL transfers live again.");
    }
}
