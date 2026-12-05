// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @notice Chainlink AggregatorV3-compatible price feed with an owner-settable
/// price. This is what the stress scenario moves: setPrice() simulates an
/// overnight price gap. 8 decimals, like a real Chainlink USD feed.
/// Testnet only.
contract MockPriceFeed is Ownable {
    uint8 public constant decimals = 8;
    int256 public price; // 8 decimals, USD per token (e.g. 250e8 == $250)
    uint80 public roundId;
    uint256 public updatedAt;

    constructor(int256 initialPrice) Ownable(msg.sender) {
        price = initialPrice;
        roundId = 1;
        updatedAt = block.timestamp;
    }

    function setPrice(int256 newPrice) external onlyOwner {
        require(newPrice > 0, "MockPriceFeed: price must be positive");
        price = newPrice;
        roundId += 1;
        updatedAt = block.timestamp;
    }

    function latestRoundData()
        external
        view
        returns (uint80 _roundId, int256 answer, uint256 startedAt, uint256 _updatedAt, uint80 answeredInRound)
    {
        return (roundId, price, updatedAt, updatedAt, roundId);
    }
}
