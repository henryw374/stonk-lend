// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Pausable} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @notice Stand-in for a tokenized stock on Base (e.g. Coinbase's tokenized
/// AAPL). 18 decimals like a normal ERC-20. The owner can mint test tokens
/// and pause/unpause transfers — pausing models a market halt / paused
/// collateral transfers, which StonkLend treats as "the market is not live".
/// Testnet only. Never mainnet.
contract MockStockToken is ERC20, ERC20Pausable, Ownable {
    constructor() ERC20("Mock Tokenized AAPL", "mAAPL") Ownable(msg.sender) {}

    function mint(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);
    }

    function pause() external onlyOwner {
        _pause();
    }

    function unpause() external onlyOwner {
        _unpause();
    }

    // ERC20Pausable requires this override in OpenZeppelin 5.x.
    function _update(address from, address to, uint256 value) internal override(ERC20, ERC20Pausable) {
        super._update(from, to, value);
    }
}
