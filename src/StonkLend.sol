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

/// @title StonkLend
/// @notice One isolated market for one governance-approved eligible asset and
/// the canonical stablecoin. This Base Sepolia prototype is not audited.
contract StonkLend is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant HEALTH_FACTOR_SCALE = 1e18;
    uint256 public constant YEAR = 365 days;
    uint256 public constant DEFAULT_MAX_PRICE_AGE = 1 hours;

    IERC20 public immutable eligibleAsset;
    IERC20 public immutable canonicalStablecoin;
    AggregatorV3Interface public immutable oracle;
    bytes32 public immutable marketId;
    uint8 public immutable assetDecimals;
    uint8 public immutable oracleDecimals;
    uint256 public immutable maxPriceAge;

    uint256 public immutable maxLtvBps;
    uint256 public immutable liquidationThresholdBps;
    uint256 public immutable annualInterestBps;

    enum MarketState {
        Active,
        Impaired
    }

    enum ImpairmentReason {
        None,
        StaleOracle,
        InvalidOracle,
        OracleUnavailable,
        CollateralTransfersPaused,
        Governance
    }

    MarketState public marketState;
    ImpairmentReason public impairmentReason;
    bool public immutable eligibleAssetApproved;

    struct Position {
        uint256 collateral;
        uint256 principal;
        uint256 interest;
        uint256 lastAccrual;
    }

    mapping(address => Position) public positions;

    event EligibleAssetApproved(address indexed asset, address indexed oracle, bytes32 indexed marketId);
    event MarketCreated(bytes32 indexed marketId, address indexed asset, address indexed stablecoin);
    event MarketStateChanged(MarketState state);
    event MarketImpairmentChanged(MarketState indexed state, ImpairmentReason indexed reason);
    event MarketFunded(address indexed provider, uint256 amount);
    event Deposited(address indexed borrower, uint256 amount);
    event Borrowed(address indexed borrower, uint256 amount);
    event Repaid(address indexed borrower, uint256 amount);
    event Withdrawn(address indexed borrower, uint256 amount);

    error ZeroAmount();
    error ExceedsMaxLTV();
    error WouldBreachLiquidationThreshold();
    error InsufficientLiquidity();
    error Overpayment();
    error InvalidPrice();
    error StalePrice();
    error UnsupportedCollateral();
    error CollateralTransfersPaused();
    error InvalidMarketParameters();
    error MarketNotActive();

    constructor(address asset, address stablecoin, address feed) Ownable(msg.sender) {
        if (asset == address(0) || stablecoin == address(0) || feed == address(0) || asset == stablecoin) {
            revert InvalidMarketParameters();
        }
        uint8 assetDecimals_ = IERC20Metadata(asset).decimals();
        uint8 oracleDecimals_ = AggregatorV3Interface(feed).decimals();
        if (assetDecimals_ > 36 || oracleDecimals_ > 36) revert InvalidMarketParameters();

        eligibleAsset = IERC20(asset);
        canonicalStablecoin = IERC20(stablecoin);
        oracle = AggregatorV3Interface(feed);
        marketId = keccak256(abi.encode(asset, stablecoin));
        assetDecimals = assetDecimals_;
        oracleDecimals = oracleDecimals_;
        maxPriceAge = DEFAULT_MAX_PRICE_AGE;
        maxLtvBps = 5_000;
        liquidationThresholdBps = 6_500;
        annualInterestBps = 500;
        eligibleAssetApproved = true;
        marketState = MarketState.Active;
        impairmentReason = ImpairmentReason.None;
        _price();
        emit EligibleAssetApproved(asset, feed, marketId);
        emit MarketCreated(marketId, asset, stablecoin);
    }

    // ---- Market administration and funding ----

    /// @notice Seed this market's native USDC liquidity for the testnet
    /// deployment. Borrowers can only draw from this market's balance.
    function fundMarket(uint256 amount) external onlyOwner {
        if (amount == 0) revert ZeroAmount();
        canonicalStablecoin.safeTransferFrom(msg.sender, address(this), amount);
        emit MarketFunded(msg.sender, amount);
    }

    function setMarketState(MarketState state) external onlyOwner {
        if (state == MarketState.Impaired) {
            _setImpaired(ImpairmentReason.Governance);
        } else {
            _recoverMarket();
        }
    }

    /// @notice Re-evaluate this market's oracle and collateral transfer safety.
    /// Anyone may publish an observed impairment, but recovery remains governed.
    function refreshMarketState() external {
        _syncImpairment();
    }

    /// @notice Restore an impaired market only after all required safety checks pass.
    function recoverMarket() external onlyOwner {
        _recoverMarket();
    }

    // ---- Market views ----

    function price() public view returns (uint256) {
        return _price();
    }

    function getMarketStatus()
        external
        view
        returns (MarketState state, ImpairmentReason reason, bool oracleHealthy, bool transfersLive)
    {
        state = marketState;
        reason = impairmentReason;
        ImpairmentReason detected = _detectedImpairment();
        oracleHealthy = detected != ImpairmentReason.InvalidOracle
            && detected != ImpairmentReason.OracleUnavailable
            && detected != ImpairmentReason.StaleOracle;
        transfersLive = detected != ImpairmentReason.CollateralTransfersPaused;
        if (state == MarketState.Active && detected != ImpairmentReason.None) {
            reason = detected;
        }
    }

    function collateralValue(address borrower) public view returns (uint256) {
        return _valueUsdc(positions[borrower].collateral);
    }

    function getCollateralBalance(address borrower) external view returns (uint256) {
        return positions[borrower].collateral;
    }

    function pendingInterest(address borrower) public view returns (uint256) {
        Position storage position = positions[borrower];
        if (position.principal == 0) return 0;
        return (position.principal * annualInterestBps * (block.timestamp - position.lastAccrual))
            / (10_000 * YEAR);
    }

    function debtWithInterest(address borrower) public view returns (uint256) {
        Position storage position = positions[borrower];
        return position.principal + position.interest + pendingInterest(borrower);
    }

    function healthFactor(address borrower) public view returns (uint256) {
        uint256 debt = debtWithInterest(borrower);
        if (debt == 0) return type(uint256).max;
        return (_valueUsd8(positions[borrower].collateral) * liquidationThresholdBps * HEALTH_FACTOR_SCALE)
            / (debt * 100 * 10_000);
    }

    function maxBorrowable(address borrower) public view returns (uint256) {
        uint256 maxDebt = (collateralValue(borrower) * maxLtvBps) / 10_000;
        uint256 debt = debtWithInterest(borrower);
        return maxDebt > debt ? maxDebt - debt : 0;
    }

    function liquidationPrice(address borrower) public view returns (uint256) {
        Position storage position = positions[borrower];
        uint256 debt = debtWithInterest(borrower);
        if (position.collateral == 0 || debt == 0) return 0;
        uint256 debtAtOracleDecimals = debt * 100;
        if (oracleDecimals > 8) debtAtOracleDecimals *= 10 ** (oracleDecimals - 8);
        else debtAtOracleDecimals /= 10 ** (8 - oracleDecimals);
        return Math.mulDiv(
            debtAtOracleDecimals,
            10_000 * (10 ** assetDecimals),
            position.collateral * liquidationThresholdBps
        );
    }

    function getMarketPosition(address borrower)
        external
        view
        returns (
            uint256 collateral,
            uint256 value,
            uint256 principal,
            uint256 interest,
            uint256 debt,
            uint256 hf,
            uint256 capacity
        )
    {
        Position storage position = positions[borrower];
        collateral = position.collateral;
        value = collateralValue(borrower);
        principal = position.principal;
        interest = position.interest + pendingInterest(borrower);
        debt = principal + interest;
        hf = healthFactor(borrower);
        capacity = maxBorrowable(borrower);
    }

    // ---- Borrower lifecycle ----

    function deposit(uint256 amount) external nonReentrant {
        _deposit(msg.sender, amount);
    }

    function _deposit(address borrower, uint256 amount) internal {
        _syncImpairment();
        _requireActive();
        if (amount == 0) revert ZeroAmount();
        _price();
        _requireTransfersLive();
        positions[borrower].collateral += amount;
        eligibleAsset.safeTransferFrom(borrower, address(this), amount);
        emit Deposited(borrower, amount);
    }

    function deposit(address token, uint256 amount) external nonReentrant {
        if (token != address(eligibleAsset)) revert UnsupportedCollateral();
        _deposit(msg.sender, amount);
    }

    function borrow(uint256 amount) external nonReentrant {
        _syncImpairment();
        _requireActive();
        if (amount == 0) revert ZeroAmount();
        _requireTransfersLive();
        _accrue(msg.sender);
        if (amount > maxBorrowable(msg.sender)) revert ExceedsMaxLTV();
        if (amount > canonicalStablecoin.balanceOf(address(this))) revert InsufficientLiquidity();
        positions[msg.sender].principal += amount;
        canonicalStablecoin.safeTransfer(msg.sender, amount);
        emit Borrowed(msg.sender, amount);
    }

    function repay(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _accrue(msg.sender);
        Position storage position = positions[msg.sender];
        uint256 totalOwed = position.principal + position.interest;
        if (amount > totalOwed) revert Overpayment();
        uint256 toInterest = amount > position.interest ? position.interest : amount;
        position.interest -= toInterest;
        position.principal -= amount - toInterest;
        canonicalStablecoin.safeTransferFrom(msg.sender, address(this), amount);
        emit Repaid(msg.sender, amount);
    }

    function withdraw(uint256 amount) external nonReentrant {
        _requireActive();
        if (amount == 0) revert ZeroAmount();
        Position storage position = positions[msg.sender];
        if (amount > position.collateral) revert ZeroAmount();
        _requireTransfersLive();
        uint256 remainingValueUsd8 = _valueUsd8(position.collateral - amount);
        uint256 debt = debtWithInterest(msg.sender);
        if (debt > 0 && remainingValueUsd8 * liquidationThresholdBps < debt * 100 * 10_000) {
            revert WouldBreachLiquidationThreshold();
        }
        position.collateral -= amount;
        eligibleAsset.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    function withdraw(address token, uint256 amount) external nonReentrant {
        if (token != address(eligibleAsset)) revert UnsupportedCollateral();
        _withdraw(msg.sender, amount);
    }

    function _withdraw(address borrower, uint256 amount) internal {
        _syncImpairment();
        _requireActive();
        if (amount == 0) revert ZeroAmount();
        Position storage position = positions[borrower];
        if (amount > position.collateral) revert ZeroAmount();
        _requireTransfersLive();
        uint256 remainingValueUsd8 = _valueUsd8(position.collateral - amount);
        uint256 debt = debtWithInterest(borrower);
        if (debt > 0 && remainingValueUsd8 * liquidationThresholdBps < debt * 100 * 10_000) {
            revert WouldBreachLiquidationThreshold();
        }
        position.collateral -= amount;
        eligibleAsset.safeTransfer(borrower, amount);
        emit Withdrawn(borrower, amount);
    }

    function _requireActive() internal view {
        // State-changing entry points call _syncImpairment before this check.
        // Keep this helper view so read-only callers cannot mutate state.
        if (marketState != MarketState.Active) {
            if (impairmentReason == ImpairmentReason.CollateralTransfersPaused) {
                revert CollateralTransfersPaused();
            }
            revert MarketNotActive();
        }
    }

    function _accrue(address borrower) internal {
        Position storage position = positions[borrower];
        uint256 pending = pendingInterest(borrower);
        if (pending > 0) position.interest += pending;
        position.lastAccrual = block.timestamp;
    }

    function _valueUsdc(uint256 amount) internal view returns (uint256) {
        return _valueUsd8(amount) / 100;
    }

    function _valueUsd8(uint256 amount) internal view returns (uint256) {
        if (amount == 0) return 0;
        uint256 valueAtOracleDecimals = Math.mulDiv(amount, _price(), 10 ** assetDecimals);
        if (oracleDecimals > 8) return valueAtOracleDecimals / 10 ** (oracleDecimals - 8);
        return valueAtOracleDecimals * 10 ** (8 - oracleDecimals);
    }

    function _price() internal view returns (uint256) {
        try oracle.latestRoundData() returns (
            uint80 roundId,
            int256 answer,
            uint256,
            uint256 updatedAt,
            uint80 answeredInRound
        ) {
            if (answer <= 0 || answeredInRound < roundId) revert InvalidPrice();
            if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > maxPriceAge) {
                revert StalePrice();
            }
            return uint256(answer);
        } catch {
            revert InvalidPrice();
        }
    }

    function _requireTransfersLive() internal view {
        try IPausable(address(eligibleAsset)).paused() returns (bool paused) {
            if (paused) revert CollateralTransfersPaused();
        } catch {}
    }

    function _syncImpairment() internal {
        ImpairmentReason detected = _detectedImpairment();
        if (detected != ImpairmentReason.None) {
            _setImpaired(detected);
        }
    }

    function _detectedImpairment() internal view returns (ImpairmentReason) {
        try IPausable(address(eligibleAsset)).paused() returns (bool paused) {
            if (paused) return ImpairmentReason.CollateralTransfersPaused;
        } catch {}

        try oracle.latestRoundData() returns (
            uint80 roundId,
            int256 answer,
            uint256,
            uint256 updatedAt,
            uint80 answeredInRound
        ) {
            if (answer <= 0 || answeredInRound < roundId) return ImpairmentReason.InvalidOracle;
            if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > maxPriceAge) {
                return ImpairmentReason.StaleOracle;
            }
        } catch {
            return ImpairmentReason.OracleUnavailable;
        }
        return ImpairmentReason.None;
    }

    function _setImpaired(ImpairmentReason reason) internal {
        if (marketState == MarketState.Impaired && impairmentReason == reason) return;
        marketState = MarketState.Impaired;
        impairmentReason = reason;
        emit MarketStateChanged(MarketState.Impaired);
        emit MarketImpairmentChanged(MarketState.Impaired, reason);
    }

    function _recoverMarket() internal {
        if (marketState == MarketState.Active) return;
        if (_detectedImpairment() != ImpairmentReason.None) revert MarketNotActive();
        marketState = MarketState.Active;
        impairmentReason = ImpairmentReason.None;
        emit MarketStateChanged(MarketState.Active);
        emit MarketImpairmentChanged(MarketState.Active, ImpairmentReason.None);
    }
}
