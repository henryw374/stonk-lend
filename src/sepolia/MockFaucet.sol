// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface IMintableToken {
    function mint(address to, uint256 amount) external;
}

/// @notice Public faucet for the Base Sepolia mock deployment.
/// Testnet only. These tokens have no real-world value.
contract MockFaucet {
    IMintableToken public immutable usdc;
    IMintableToken public immutable firstCollateral;
    IMintableToken public immutable secondCollateral;

    uint256 public constant USDC_AMOUNT = 25_000e6;
    uint256 public constant COLLATERAL_AMOUNT = 100 ether;
    uint256 public constant COOLDOWN = 1 hours;

    mapping(address => uint256) public nextClaimAt;

    error ClaimCooldown(uint256 availableAt);

    constructor(address usdc_, address firstCollateral_, address secondCollateral_) {
        usdc = IMintableToken(usdc_);
        firstCollateral = IMintableToken(firstCollateral_);
        secondCollateral = IMintableToken(secondCollateral_);
    }

    function claim() external {
        uint256 availableAt = nextClaimAt[msg.sender];
        if (block.timestamp < availableAt) revert ClaimCooldown(availableAt);
        nextClaimAt[msg.sender] = block.timestamp + COOLDOWN;
        usdc.mint(msg.sender, USDC_AMOUNT);
        firstCollateral.mint(msg.sender, COLLATERAL_AMOUNT);
        secondCollateral.mint(msg.sender, COLLATERAL_AMOUNT);
    }
}
