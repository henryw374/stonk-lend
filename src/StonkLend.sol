// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @notice Minimal pause interface. The mock stock token implements it
/// (ERC20Pausable); a real tokenized stock on Base would too.
interface IPausable {
    function paused() external view returns (bool);
}

/// @notice Minimal Chainlink AggregatorV3 interface — the only price source
/// StonkLend trusts. The feed is injected at deploy time; no price is ever
/// hard-coded in this contract.
interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @title StonkLend — minimal stock-backed lending
/// @notice Deposit a tokenized stock as collateral, borrow stablecoins
/// against it, repay, withdraw. Built for Base's Stocks Maxxing Season,
/// Programmable Stock Markets track, suggested idea 3.3 (stock-backed loans).
/// @dev Single-pool design: the contract itself is the lender. It must be
/// funded with USDC (by the owner) before anyone can borrow; repayments
/// return to the pool. Interest is simple, 5% APR, accruing per second.
/// Collateral is 18 decimals, USDC is 6 decimals, the price feed is 8
/// decimals. All USD values are handled internally in 8-decimal USD
/// (matching the feed) and converted to USDC (6 decimals) at the edges.
/// Not audited. Base Sepolia testnet only. No real funds.
contract StonkLend is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ---- Parameters (conservative by design) ----
    uint256 public constant MAX_LTV_BPS = 5_000; // 50%: most you may borrow
    uint256 public constant LIQUIDATION_THRESHOLD_BPS = 6_500; // 65%: below this health, liquidatable
    uint256 public constant LIQUIDATION_BONUS_BPS = 500; // 5%: collateral discount for liquidators
    uint256 public constant APR_BPS = 500; // 5% simple interest per year
    uint256 public constant YEAR = 365 days;
    uint256 public constant HEALTH_FACTOR_SCALE = 1e18; // health factor 1.0 == 1e18

    IERC20 public immutable collateral; // e.g. tokenized stock, 18 decimals
    IERC20 public immutable usdc; // 6 decimals
    AggregatorV3Interface public immutable priceFeed; // 8 decimals, USD per token

    struct Position {
        uint256 collateral; // 18 decimals
        uint256 principal; // USDC, 6 decimals
        uint256 interest; // USDC, 6 decimals — checkpointed accrued interest
        uint256 lastAccrual; // timestamp of last interest checkpoint
    }

    mapping(address => Position) public positions;

    event Deposited(address indexed user, uint256 amount);
    event Borrowed(address indexed user, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event Withdrawn(address indexed user, uint256 amount);
    event Liquidated(address indexed user, address indexed liquidator, uint256 repaid, uint256 seized);

    error ZeroAmount();
    error ExceedsMaxLTV();
    error WouldBreachLiquidationThreshold();
    error PositionHealthy();
    error CollateralTransfersPaused();
    error InsufficientLiquidity();
    error Overpayment();
    error LiquidationExceedsCollateral();
    error InvalidPrice();

    constructor(address _collateral, address _usdc, address _priceFeed) Ownable(msg.sender) {
        require(_collateral != address(0), "StonkLend: collateral is zero address");
        require(_usdc != address(0), "StonkLend: usdc is zero address");
        require(_priceFeed != address(0), "StonkLend: price feed is zero address");
        collateral = IERC20(_collateral);
        usdc = IERC20(_usdc);
        priceFeed = AggregatorV3Interface(_priceFeed);
    }

    // ---- Views ----

    /// @notice Current stock price from the feed, 8 decimals (USD per token).
    function price() public view returns (uint256) {
        (, int256 answer,,,) = priceFeed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        return uint256(answer);
    }

    /// @notice Collateral value in USDC (6 decimals).
    /// @dev collateral (18dp) * price (8dp) / 1e18 = USD with 8dp; / 100 -> 6dp.
    function collateralValue(address user) public view returns (uint256) {
        return (positions[user].collateral * price()) / 1e20;
    }

    /// @notice Interest accrued since the last checkpoint, USDC (6 decimals).
    function pendingInterest(address user) public view returns (uint256) {
        Position storage pos = positions[user];
        if (pos.principal == 0) return 0;
        uint256 elapsed = block.timestamp - pos.lastAccrual;
        return (pos.principal * APR_BPS * elapsed) / (10_000 * YEAR);
    }

    /// @notice Total debt: principal + all accrued interest, USDC (6 decimals).
    function debtWithInterest(address user) public view returns (uint256) {
        return positions[user].principal + positions[user].interest + pendingInterest(user);
    }

    /// @notice Health factor, scaled by 1e18. < 1e18 means liquidatable.
    /// Infinite (type(uint256).max) when there is no debt.
    function healthFactor(address user) public view returns (uint256) {
        uint256 debt = debtWithInterest(user);
        if (debt == 0) return type(uint256).max;
        // HF = collateralValue * threshold / debt, in USD with 8dp on both sides.
        uint256 valueUsd8 = collateralValue(user) * 100;
        return (valueUsd8 * LIQUIDATION_THRESHOLD_BPS * HEALTH_FACTOR_SCALE) / (debt * 100 * 10_000);
    }

    /// @notice Most the user may borrow right now, USDC (6 decimals).
    function maxBorrowable(address user) public view returns (uint256) {
        uint256 maxDebt = (collateralValue(user) * MAX_LTV_BPS) / 10_000;
        uint256 debt = debtWithInterest(user);
        return maxDebt > debt ? maxDebt - debt : 0;
    }

    /// @notice The stock price (8 decimals) at which this position becomes
    /// liquidatable (health factor == 1). 0 when there is no debt.
    function liquidationPrice(address user) public view returns (uint256) {
        Position storage pos = positions[user];
        uint256 debt = debtWithInterest(user);
        if (debt == 0 || pos.collateral == 0) return 0;
        // HF == 1 when collateral * P / 1e18 * 0.65 == debt (in USD 8dp):
        // P = debtUsd8 * 1e18 * 10_000 / (collateral * 6_500)
        uint256 debtUsd8 = debt * 100;
        return (debtUsd8 * 1e18 * 10_000) / (pos.collateral * LIQUIDATION_THRESHOLD_BPS);
    }

    /// @notice Full position snapshot.
    function getPosition(address user)
        external
        view
        returns (uint256 collateralAmount, uint256 principal, uint256 accruedInterest, uint256 hf)
    {
        Position storage pos = positions[user];
        return (pos.collateral, pos.principal, pos.interest + pendingInterest(user), healthFactor(user));
    }

    // ---- Actions ----

    /// @notice Deposit collateral. Reverts while collateral transfers are paused.
    function deposit(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _requireTransfersLive();
        positions[msg.sender].collateral += amount;
        collateral.safeTransferFrom(msg.sender, address(this), amount);
        emit Deposited(msg.sender, amount);
    }

    /// @notice Borrow USDC up to the 50% max LTV. Reverts while collateral
    /// transfers are paused (a paused market is not a market you can safely
    /// lend into) and if the pool has too little USDC.
    function borrow(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _requireTransfersLive();
        _accrue(msg.sender);
        if (amount > maxBorrowable(msg.sender)) revert ExceedsMaxLTV();
        if (amount > usdc.balanceOf(address(this))) revert InsufficientLiquidity();
        positions[msg.sender].principal += amount;
        usdc.safeTransfer(msg.sender, amount);
        emit Borrowed(msg.sender, amount);
    }

    /// @notice Repay debt + accrued interest. Pays interest first, then
    /// principal. Reverts if the amount exceeds the total owed.
    function repay(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _accrue(msg.sender);
        Position storage pos = positions[msg.sender];
        uint256 totalOwed = pos.principal + pos.interest;
        if (amount > totalOwed) revert Overpayment();
        uint256 toInterest = amount > pos.interest ? pos.interest : amount;
        pos.interest -= toInterest;
        pos.principal -= (amount - toInterest);
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        emit Repaid(msg.sender, amount);
    }

    /// @notice Withdraw collateral. Only if the remaining position stays
    /// above the liquidation threshold (health factor >= 1).
    function withdraw(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _requireTransfersLive();
        Position storage pos = positions[msg.sender];
        require(amount <= pos.collateral, "StonkLend: insufficient collateral");
        uint256 remaining = pos.collateral - amount;
        if (debtWithInterest(msg.sender) > 0) {
            // Remaining collateral must still cover the debt at the threshold.
            uint256 remainingValueUsd8 = (remaining * price()) / 1e18;
            uint256 debtUsd8 = debtWithInterest(msg.sender) * 100;
            if (remainingValueUsd8 * LIQUIDATION_THRESHOLD_BPS < debtUsd8 * 10_000) {
                revert WouldBreachLiquidationThreshold();
            }
        }
        pos.collateral = remaining;
        collateral.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    /// @notice Repay part of an unhealthy user's debt and receive their
    /// collateral at a 5% discount. Reverts if the position is healthy, if
    /// collateral transfers are paused (liquidation is impossible while
    /// paused — this is a modelled risk of the design, not a bug), or if the
    /// seized collateral would exceed what the user holds.
    function liquidate(address user, uint256 repayAmount) external nonReentrant {
        if (repayAmount == 0) revert ZeroAmount();
        _requireTransfersLive();
        if (healthFactor(user) >= HEALTH_FACTOR_SCALE) revert PositionHealthy();
        _accrue(user);
        Position storage pos = positions[user];
        uint256 totalOwed = pos.principal + pos.interest;
        if (repayAmount > totalOwed) revert Overpayment();
        // Collateral seized: repayAmount worth of stock at the current price,
        // plus the 5% liquidation bonus. Multiply before dividing to avoid
        // rounding the liquidator short by a wei.
        uint256 seized = (repayAmount * 100 * 1e18 * (10_000 + LIQUIDATION_BONUS_BPS))
            / (price() * 10_000);
        if (seized > pos.collateral) revert LiquidationExceedsCollateral();
        uint256 toInterest = repayAmount > pos.interest ? pos.interest : repayAmount;
        pos.interest -= toInterest;
        pos.principal -= (repayAmount - toInterest);
        pos.collateral -= seized;
        usdc.safeTransferFrom(msg.sender, address(this), repayAmount);
        collateral.safeTransfer(msg.sender, seized);
        emit Liquidated(user, msg.sender, repayAmount, seized);
    }

    /// @notice Owner funds the lending pool with USDC.
    function fundPool(uint256 amount) external onlyOwner {
        usdc.safeTransferFrom(msg.sender, address(this), amount);
    }

    // ---- Internals ----

    /// @notice Move pending interest into storage and reset the clock.
    function _accrue(address user) internal {
        Position storage pos = positions[user];
        uint256 pending = pendingInterest(user);
        if (pending > 0) pos.interest += pending;
        pos.lastAccrual = block.timestamp;
    }

    /// @notice Collateral transfers paused means the market is not live:
    /// deposit, borrow, withdraw and liquidate all stop. Repay still works.
    function _requireTransfersLive() internal view {
        if (IPausable(address(collateral)).paused()) revert CollateralTransfersPaused();
    }
}
