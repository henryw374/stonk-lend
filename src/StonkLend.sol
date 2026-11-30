// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

interface IPausable {
    function paused() external view returns (bool);
}

interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @title StonkLend — multi-asset stock-backed lending
/// @notice Users may deposit any owner-registered ERC-20 collateral assets,
/// borrow against the combined basket, and repay one shared debt balance.
/// The contract itself is the lender and must be funded with USDC by the owner.
/// Interest is simple, 5% APR, accruing per second.
/// Not audited. Base Sepolia testnet only. No real funds.
contract StonkLend is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_LTV_BPS = 5_000;
    uint256 public constant LIQUIDATION_THRESHOLD_BPS = 6_500;
    uint256 public constant LIQUIDATION_BONUS_BPS = 500;
    uint256 public constant APR_BPS = 500;
    uint256 public constant YEAR = 365 days;
    uint256 public constant HEALTH_FACTOR_SCALE = 1e18;
    uint256 public constant DEFAULT_MAX_PRICE_AGE = 1 hours;

    IERC20 public immutable collateral;
    IERC20 public immutable usdc;
    AggregatorV3Interface public immutable priceFeed;

    struct CollateralConfig {
        IERC20 token;
        AggregatorV3Interface priceFeed;
        uint8 tokenDecimals;
        uint8 feedDecimals;
        uint256 maxPriceAge;
        bool active;
    }

    struct Position {
        uint256 principal;
        uint256 interest;
        uint256 lastAccrual;
    }

    mapping(address => CollateralConfig) public collateralConfigs;
    address[] public collateralAssets;
    mapping(address => mapping(address => uint256)) public collateralBalances;
    mapping(address => Position) public positions;

    event CollateralRegistered(address indexed token, address indexed priceFeed, uint256 maxPriceAge);
    event CollateralStatusChanged(address indexed token, bool active);
    event Deposited(address indexed user, address indexed token, uint256 amount);
    event Borrowed(address indexed user, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event Withdrawn(address indexed user, address indexed token, uint256 amount);
    event Liquidated(address indexed user, address indexed liquidator, uint256 repaid);

    error ZeroAmount();
    error ExceedsMaxLTV();
    error WouldBreachLiquidationThreshold();
    error PositionHealthy();
    error CollateralTransfersPaused();
    error InsufficientLiquidity();
    error Overpayment();
    error LiquidationExceedsCollateral();
    error InvalidPrice();
    error StalePrice();
    error UnsupportedCollateral();
    error InactiveCollateral();
    error InvalidCollateral();

    constructor(address _collateral, address _usdc, address _priceFeed) Ownable(msg.sender) {
        require(_collateral != address(0), "StonkLend: collateral is zero address");
        require(_usdc != address(0), "StonkLend: usdc is zero address");
        require(_priceFeed != address(0), "StonkLend: price feed is zero address");
        collateral = IERC20(_collateral);
        usdc = IERC20(_usdc);
        priceFeed = AggregatorV3Interface(_priceFeed);
        _registerCollateral(_collateral, _priceFeed, DEFAULT_MAX_PRICE_AGE);
    }

    // ---- Collateral registry ----

    /// @notice Owner registers a trusted token/feed pair for basket collateral.
    function registerCollateral(address token, address feed, uint256 maxPriceAge) external onlyOwner {
        _registerCollateral(token, feed, maxPriceAge);
    }

    /// @notice Disable or re-enable new deposits for a registered asset.
    /// Existing balances remain withdrawable and liquidatable while the feed is valid.
    function setCollateralActive(address token, bool active) external onlyOwner {
        CollateralConfig storage config = collateralConfigs[token];
        if (address(config.token) == address(0)) revert UnsupportedCollateral();
        config.active = active;
        emit CollateralStatusChanged(token, active);
    }

    function collateralAssetsLength() external view returns (uint256) {
        return collateralAssets.length;
    }

    // ---- Views ----

    function price() public view returns (uint256) {
        return _price(collateralConfigs[address(collateral)]);
    }

    function price(address token) public view returns (uint256) {
        CollateralConfig storage config = collateralConfigs[token];
        if (address(config.token) == address(0)) revert UnsupportedCollateral();
        return _price(config);
    }

    /// @notice Total basket value in USDC units.
    function collateralValue(address user) public view returns (uint256) {
        return _collateralValueUsdc(user);
    }

    /// @notice One asset's value in USDC units.
    function collateralValue(address user, address token) public view returns (uint256) {
        return _valueUsdc(token, collateralBalances[user][token]);
    }

    function getCollateralBalance(address user, address token) external view returns (uint256) {
        return collateralBalances[user][token];
    }

    function pendingInterest(address user) public view returns (uint256) {
        Position storage pos = positions[user];
        if (pos.principal == 0) return 0;
        uint256 elapsed = block.timestamp - pos.lastAccrual;
        return (pos.principal * APR_BPS * elapsed) / (10_000 * YEAR);
    }

    function debtWithInterest(address user) public view returns (uint256) {
        return positions[user].principal + positions[user].interest + pendingInterest(user);
    }

    function healthFactor(address user) public view returns (uint256) {
        uint256 debt = debtWithInterest(user);
        if (debt == 0) return type(uint256).max;
        uint256 valueUsd8 = _collateralValueUsd8(user);
        return (valueUsd8 * LIQUIDATION_THRESHOLD_BPS * HEALTH_FACTOR_SCALE) / (debt * 100 * 10_000);
    }

    function maxBorrowable(address user) public view returns (uint256) {
        uint256 maxDebt = (collateralValue(user) * MAX_LTV_BPS) / 10_000;
        uint256 debt = debtWithInterest(user);
        return maxDebt > debt ? maxDebt - debt : 0;
    }

    /// @notice Liquidation price for a single-asset basket. Returns zero for
    /// a basket containing multiple assets because no single price represents it.
    function liquidationPrice(address user) public view returns (uint256) {
        address asset = address(0);
        uint256 balance = 0;
        for (uint256 i = 0; i < collateralAssets.length; i++) {
            address token = collateralAssets[i];
            uint256 amount = collateralBalances[user][token];
            if (amount == 0) continue;
            if (asset != address(0)) return 0;
            asset = token;
            balance = amount;
        }
        uint256 debt = debtWithInterest(user);
        if (asset == address(0) || debt == 0) return 0;
        CollateralConfig storage config = collateralConfigs[asset];
        uint256 debtUsd8 = debt * 100;
        uint256 debtAtFeedDecimals = config.feedDecimals > 8
            ? debtUsd8 * (10 ** (config.feedDecimals - 8))
            : debtUsd8 / (10 ** (8 - config.feedDecimals));
        return Math.mulDiv(
            debtAtFeedDecimals,
            10_000 * (10 ** config.tokenDecimals),
            balance * LIQUIDATION_THRESHOLD_BPS
        );
    }

    /// @notice Full shared-debt position snapshot. The first value is total
    /// basket value in USDC units.
    function getPosition(address user)
        external
        view
        returns (uint256 basketValue, uint256 principal, uint256 accruedInterest, uint256 hf)
    {
        Position storage pos = positions[user];
        return (collateralValue(user), pos.principal, pos.interest + pendingInterest(user), healthFactor(user));
    }

    // ---- Actions ----

    function deposit(uint256 amount) external nonReentrant {
        _deposit(msg.sender, address(collateral), amount);
    }

    function deposit(address token, uint256 amount) external nonReentrant {
        _deposit(msg.sender, token, amount);
    }

    function borrow(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _requireBasketTransfersLive(msg.sender);
        _accrue(msg.sender);
        if (amount > maxBorrowable(msg.sender)) revert ExceedsMaxLTV();
        if (amount > usdc.balanceOf(address(this))) revert InsufficientLiquidity();
        positions[msg.sender].principal += amount;
        usdc.safeTransfer(msg.sender, amount);
        emit Borrowed(msg.sender, amount);
    }

    function repay(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _accrue(msg.sender);
        Position storage pos = positions[msg.sender];
        uint256 totalOwed = pos.principal + pos.interest;
        if (amount > totalOwed) revert Overpayment();
        uint256 toInterest = amount > pos.interest ? pos.interest : amount;
        pos.interest -= toInterest;
        pos.principal -= amount - toInterest;
        usdc.safeTransferFrom(msg.sender, address(this), amount);
        emit Repaid(msg.sender, amount);
    }

    function withdraw(uint256 amount) external nonReentrant {
        _withdraw(msg.sender, address(collateral), amount);
    }

    function withdraw(address token, uint256 amount) external nonReentrant {
        _withdraw(msg.sender, token, amount);
    }

    function liquidate(address user, uint256 repayAmount) external nonReentrant {
        if (repayAmount == 0) revert ZeroAmount();
        _requireBasketTransfersLive(user);
        if (healthFactor(user) >= HEALTH_FACTOR_SCALE) revert PositionHealthy();
        _accrue(user);
        Position storage pos = positions[user];
        uint256 totalOwed = pos.principal + pos.interest;
        if (repayAmount > totalOwed) revert Overpayment();

        uint256 totalValueUsd8 = _collateralValueUsd8(user);
        uint256 targetSeizedUsd8 = (repayAmount * 100 * (10_000 + LIQUIDATION_BONUS_BPS)) / 10_000;
        if (targetSeizedUsd8 > totalValueUsd8) revert LiquidationExceedsCollateral();

        uint256[] memory seizedAmounts = new uint256[](collateralAssets.length);
        for (uint256 i = 0; i < collateralAssets.length; i++) {
            address token = collateralAssets[i];
            uint256 balance = collateralBalances[user][token];
            if (balance == 0) continue;
            uint256 assetValueUsd8 = _valueUsd8(token, balance);
            uint256 seizedValueUsd8 = Math.mulDiv(assetValueUsd8, targetSeizedUsd8, totalValueUsd8);
            uint256 seized = _amountForUsd8(token, seizedValueUsd8);
            if (seized > balance) revert LiquidationExceedsCollateral();
            seizedAmounts[i] = seized;
        }

        uint256 toInterest = repayAmount > pos.interest ? pos.interest : repayAmount;
        pos.interest -= toInterest;
        pos.principal -= repayAmount - toInterest;
        for (uint256 i = 0; i < collateralAssets.length; i++) {
            uint256 seized = seizedAmounts[i];
            if (seized == 0) continue;
            address token = collateralAssets[i];
            collateralBalances[user][token] -= seized;
            IERC20(token).safeTransfer(msg.sender, seized);
        }
        usdc.safeTransferFrom(msg.sender, address(this), repayAmount);
        emit Liquidated(user, msg.sender, repayAmount);
    }

    function fundPool(uint256 amount) external onlyOwner {
        usdc.safeTransferFrom(msg.sender, address(this), amount);
    }

    function withdrawUSDC(address recipient, uint256 amount) external onlyOwner {
        require(recipient != address(0), "StonkLend: recipient is zero address");
        usdc.safeTransfer(recipient, amount);
    }

    // ---- Internals ----

    function _registerCollateral(address token, address feed, uint256 maxPriceAge) internal {
        if (token == address(0) || feed == address(0) || token == address(usdc) || maxPriceAge == 0) {
            revert InvalidCollateral();
        }
        if (address(collateralConfigs[token].token) != address(0)) revert InvalidCollateral();
        uint8 tokenDecimals = IERC20Metadata(token).decimals();
        uint8 feedDecimals = AggregatorV3Interface(feed).decimals();
        if (tokenDecimals > 36 || feedDecimals > 36) revert InvalidCollateral();
        CollateralConfig storage config = collateralConfigs[token];
        config.token = IERC20(token);
        config.priceFeed = AggregatorV3Interface(feed);
        config.tokenDecimals = tokenDecimals;
        config.feedDecimals = feedDecimals;
        config.maxPriceAge = maxPriceAge;
        config.active = true;
        _price(config);
        collateralAssets.push(token);
        emit CollateralRegistered(token, feed, maxPriceAge);
    }

    function _deposit(address user, address token, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        CollateralConfig storage config = collateralConfigs[token];
        if (address(config.token) == address(0)) revert UnsupportedCollateral();
        if (!config.active) revert InactiveCollateral();
        _price(config);
        _requireTransfersLive(token);
        collateralBalances[user][token] += amount;
        config.token.safeTransferFrom(user, address(this), amount);
        emit Deposited(user, token, amount);
    }

    function _withdraw(address user, address token, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        CollateralConfig storage config = collateralConfigs[token];
        if (address(config.token) == address(0)) revert UnsupportedCollateral();
        uint256 balance = collateralBalances[user][token];
        require(amount <= balance, "StonkLend: insufficient collateral");
        _requireTransfersLive(token);
        uint256 remainingValueUsd8 = _collateralValueUsd8(user) - _valueUsd8(token, amount);
        if (debtWithInterest(user) > 0
            && remainingValueUsd8 * LIQUIDATION_THRESHOLD_BPS < debtWithInterest(user) * 100 * 10_000)
        {
            revert WouldBreachLiquidationThreshold();
        }
        collateralBalances[user][token] = balance - amount;
        config.token.safeTransfer(user, amount);
        emit Withdrawn(user, token, amount);
    }

    function _accrue(address user) internal {
        Position storage pos = positions[user];
        uint256 pending = pendingInterest(user);
        if (pending > 0) pos.interest += pending;
        pos.lastAccrual = block.timestamp;
    }

    function _collateralValueUsdc(address user) internal view returns (uint256 total) {
        return _collateralValueUsd8(user) / 100;
    }

    function _collateralValueUsd8(address user) internal view returns (uint256 total) {
        for (uint256 i = 0; i < collateralAssets.length; i++) {
            total += _valueUsd8(collateralAssets[i], collateralBalances[user][collateralAssets[i]]);
        }
    }

    function _valueUsdc(address token, uint256 amount) internal view returns (uint256) {
        return _valueUsd8(token, amount) / 100;
    }

    function _valueUsd8(address token, uint256 amount) internal view returns (uint256) {
        if (amount == 0) return 0;
        CollateralConfig storage config = collateralConfigs[token];
        if (address(config.token) == address(0)) revert UnsupportedCollateral();
        uint256 valueAtFeedDecimals = Math.mulDiv(amount, _price(config), 10 ** config.tokenDecimals);
        if (config.feedDecimals > 8) {
            return valueAtFeedDecimals / (10 ** (config.feedDecimals - 8));
        }
        return valueAtFeedDecimals * (10 ** (8 - config.feedDecimals));
    }

    function _amountForUsd8(address token, uint256 valueUsd8) internal view returns (uint256) {
        CollateralConfig storage config = collateralConfigs[token];
        uint256 valueAtFeedDecimals = config.feedDecimals > 8
            ? valueUsd8 * (10 ** (config.feedDecimals - 8))
            : valueUsd8 / (10 ** (8 - config.feedDecimals));
        return Math.mulDiv(valueAtFeedDecimals, 10 ** config.tokenDecimals, _price(config));
    }

    function _price(CollateralConfig storage config) internal view returns (uint256) {
        (, int256 answer,, uint256 updatedAt,) = config.priceFeed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (updatedAt > block.timestamp || block.timestamp - updatedAt > config.maxPriceAge) revert StalePrice();
        return uint256(answer);
    }

    function _requireBasketTransfersLive(address user) internal view {
        for (uint256 i = 0; i < collateralAssets.length; i++) {
            if (collateralBalances[user][collateralAssets[i]] > 0) _requireTransfersLive(collateralAssets[i]);
        }
    }

    function _requireTransfersLive(address token) internal view {
        try IPausable(token).paused() returns (bool paused) {
            if (paused) revert CollateralTransfersPaused();
        } catch {
            // Generic ERC-20 collateral does not need to implement paused().
        }
    }
}
