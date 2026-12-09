// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {UUPSUpgradeable} from "@openzeppelin/contracts/proxy/utils/UUPSUpgradeable.sol";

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

interface IAssetDiscoveryRegistry {
    function riskGovernance() external view returns (address);
    function isEligibleMarket(address market) external view returns (bool);
}

/// @title StonkLend
/// @notice One isolated market for one eligible Base B20 tokenized equity and
/// the canonical stablecoin. This prototype is not audited.
contract StonkLend is Initializable, Ownable, ReentrancyGuard, UUPSUpgradeable {
    using SafeERC20 for IERC20;

    uint256 public constant HEALTH_FACTOR_SCALE = 1e18;
    uint256 public constant YEAR = 365 days;
    uint256 public constant DEFAULT_MAX_PRICE_AGE = 72 hours;
    uint256 public constant DEFAULT_GOVERNANCE_DELAY = 2 days;
    uint256 public constant BASE_RATE_BPS = 500;
    uint256 public constant MAX_RATE_BPS = 6_500;
    uint256 public constant RATE_SLOPE_BPS = 1_500;

    IERC20 public eligibleAsset;
    IERC20 public canonicalStablecoin;
    AggregatorV3Interface public oracle;
    bytes32 public marketId;
    uint8 public assetDecimals;
    uint8 public oracleDecimals;
    uint256 public maxPriceAge;

    // Retains the former risk-limit slot for proxy storage compatibility.
    uint256 private __legacyRiskLimitSlot;
    uint256 public liquidationThresholdBps;
    uint256 public annualInterestBps;
    uint256 public auctionDuration;
    uint256 public maxAuctionDiscountBps;
    address public riskGovernance;
    uint256 public governanceDelay;
    address public assetDiscoveryRegistry;

    enum MarketState {
        Active,
        Impaired,
        Recovery
    }

    enum RiskParameter {
        Reserved0,
        LiquidationThresholdBps,
        AnnualInterestBps,
        MaxPriceAge,
        AuctionDuration,
        MaxAuctionDiscountBps,
        Oracle
    }

    struct PendingRiskChange {
        uint256 value;
        address targetOracle;
        uint256 eta;
        bool exists;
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
    bytes32 public governanceImpairmentReason;
    mapping(RiskParameter => PendingRiskChange) public pendingRiskChanges;

    struct Position {
        uint256 collateral;
        uint256 principal;
        uint256 interest;
        uint256 lastAccrual;
        uint256 rateBps;
    }

    mapping(address => Position) public positions;
    address[] private borrowers;
    mapping(address => bool) private borrowerTracked;
    mapping(address => uint256) public pendingBorrow;
    mapping(address => bool) private pendingBorrowQueued;
    address[] private pendingBorrowQueue;
    uint256 private pendingBorrowHead;
    uint256 public totalPendingBorrow;

    struct Auction {
        address borrower;
        uint256 initialCollateral;
        uint256 collateralRemaining;
        uint256 debtRemaining;
        uint256 startPrice;
        uint256 startTime;
        uint256 endTime;
        uint256 maxDiscountBps;
        bool active;
    }

    mapping(uint256 => Auction) public auctions;
    mapping(address => uint256) public activeAuctionId;
    uint256 public nextAuctionId = 1;
    mapping(address => uint256) public balanceOf;
    uint256 public totalShares;
    uint256 public totalPrincipal;
    uint256 public totalInterestAccrued;
    uint256 public lastMarketAccrual;
    uint256 public lastUtilizationBps;
    uint256 public lastRateBps;
    uint256 public badDebt;
    uint256 public totalBadDebtRecorded;
    uint256 public totalBadDebtRecovered;

    struct RateSnapshot {
        uint256 utilizationBps;
        uint256 rateBps;
        uint256 timestamp;
    }

    RateSnapshot public rateSnapshot;
    mapping(address => uint256) private _safetyMarginBps;
    mapping(address => bool) private _safetyMarginSet;

    event MarketCreated(bytes32 indexed marketId, address indexed asset, address indexed stablecoin);
    event MarketStateChanged(MarketState state);
    event EmergencyMarketStateChanged(MarketState indexed state, bytes32 indexed reason);
    event RiskChangeScheduled(
        RiskParameter indexed parameter, uint256 value, address indexed targetOracle, uint256 eta
    );
    event RiskChangeCancelled(RiskParameter indexed parameter);
    event RiskChangeActivated(RiskParameter indexed parameter, uint256 value, address indexed targetOracle);
    event MarketImpairmentChanged(MarketState indexed state, ImpairmentReason indexed reason);
    event MarketFunded(address indexed provider, uint256 amount);
    event LiquiditySupplied(address indexed provider, uint256 amount, uint256 shares);
    event LiquidityWithdrawn(address indexed provider, uint256 amount, uint256 shares);
    event RateSnapshotUpdated(uint256 utilizationBps, uint256 rateBps, uint256 timestamp);
    event Deposited(address indexed borrower, uint256 amount);
    event Borrowed(address indexed borrower, uint256 amount);
    event BorrowRequestUpdated(address indexed borrower, uint256 amount);
    event Repaid(address indexed borrower, uint256 amount);
    event Withdrawn(address indexed borrower, uint256 amount);
    event AuctionStarted(
        uint256 indexed auctionId,
        address indexed borrower,
        uint256 collateralAmount,
        uint256 debtAmount,
        uint256 startPrice,
        uint256 endTime,
        uint256 maxDiscountBps
    );
    event AuctionSettled(
        uint256 indexed auctionId,
        address indexed borrower,
        address indexed liquidator,
        uint256 collateralAmount,
        uint256 payment
    );
    event AuctionExpired(uint256 indexed auctionId, address indexed borrower);
    event BadDebtRecorded(
        uint256 indexed auctionId, address indexed borrower, uint256 amount, uint256 collateralRemaining
    );
    event BadDebtRecovered(address indexed payer, uint256 amount, uint256 remaining);
    event SafetyMarginUpdated(address indexed borrower, uint256 safetyMarginBps);

    error ZeroAmount();
    error ExceedsEffectiveBorrowLTV();
    error WouldBreachLiquidationThreshold();
    error InsufficientLiquidity();
    error Overpayment();
    error InvalidPrice();
    error StalePrice();
    error UnsupportedCollateral();
    error CollateralTransfersPaused();
    error InvalidMarketParameters();
    error MarketNotActive();
    error NotRiskGovernance();
    error TimelockNotExpired();
    error NoPendingRiskChange();
    error PositionHealthy();
    error AuctionAlreadyActive();
    error AuctionNotFound();
    error AuctionNotActive();
    error AuctionHasExpired();
    error InvalidAuctionAmount();
    error AuctionBoundsExceeded();
    error AuctionSettlementBlocked();
    error BadDebtRecoveryExceeded();
    error NoBadDebtToRecover();
    error UnauthorizedCaller();

    constructor() Ownable(address(this)) {
        _disableInitializers();
    }

    function initialize(address asset, address stablecoin, address feed, address registry, address initialOwner)
        external
        initializer
    {
        if (
            asset == address(0) || stablecoin == address(0) || feed == address(0) || registry == address(0)
                || asset == stablecoin
        ) {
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
        liquidationThresholdBps = 6_500;
        annualInterestBps = 500;
        auctionDuration = 1 days;
        maxAuctionDiscountBps = 1_000;
        riskGovernance = IAssetDiscoveryRegistry(registry).riskGovernance();
        governanceDelay = DEFAULT_GOVERNANCE_DELAY;
        assetDiscoveryRegistry = registry;
        _transferOwnership(initialOwner);
        marketState = MarketState.Active;
        impairmentReason = ImpairmentReason.None;
        lastMarketAccrual = block.timestamp;
        lastRateBps = BASE_RATE_BPS;
        rateSnapshot = RateSnapshot(0, BASE_RATE_BPS, block.timestamp);
        _validateOracleLiveness();
        emit MarketCreated(marketId, asset, stablecoin);
    }

    // ---- Market administration and funding ----

    /// @notice Seed this market's native USDC liquidity for the testnet
    /// deployment. Borrowers can only draw from this market's balance.
    function fundMarket(uint256 amount) external onlyOwner {
        _supply(msg.sender, amount);
        _matchPendingBorrowers();
        emit MarketFunded(msg.sender, amount);
    }

    function supply(uint256 amount) external nonReentrant {
        _supply(msg.sender, amount);
        _matchPendingBorrowers();
    }

    function supplyFor(address provider, uint256 amount) external nonReentrant {
        if (msg.sender != assetDiscoveryRegistry) revert UnauthorizedCaller();
        _supplyTransferred(provider, amount);
        _matchPendingBorrowers();
    }

    function _supply(address provider, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        _syncImpairment();
        _requireActive();
        _accrueMarket();
        uint256 assets = totalAssets();
        uint256 shares = totalShares == 0 ? amount : (amount * totalShares) / assets;
        if (shares == 0) revert ZeroAmount();
        canonicalStablecoin.safeTransferFrom(provider, address(this), amount);
        balanceOf[provider] += shares;
        totalShares += shares;
        _checkpointRate();
        emit LiquiditySupplied(provider, amount, shares);
    }

    function _supplyTransferred(address provider, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        _syncImpairment();
        _requireActive();
        _accrueMarket();
        uint256 assets = totalAssets() - amount;
        uint256 shares = totalShares == 0 ? amount : (amount * totalShares) / assets;
        if (shares == 0) revert ZeroAmount();
        balanceOf[provider] += shares;
        totalShares += shares;
        _checkpointRate();
        emit LiquiditySupplied(provider, amount, shares);
    }

    function withdrawLiquidity(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        _accrueMarket();
        uint256 available = availableWithdrawal(msg.sender);
        if (amount > available) revert InsufficientLiquidity();
        uint256 assets = totalAssets();
        uint256 shares = (amount * totalShares + assets - 1) / assets;
        balanceOf[msg.sender] -= shares;
        totalShares -= shares;
        canonicalStablecoin.safeTransfer(msg.sender, amount);
        _checkpointRate();
        emit LiquidityWithdrawn(msg.sender, amount, shares);
    }

    function liquidityClaim(address provider) public view returns (uint256) {
        if (totalShares == 0) return 0;
        return (balanceOf[provider] * totalAssets()) / totalShares;
    }

    function availableWithdrawal(address provider) public view returns (uint256) {
        uint256 claim = liquidityClaim(provider);
        uint256 cash = cashLiquidity();
        return claim < cash ? claim : cash;
    }

    function cashLiquidity() public view returns (uint256) {
        return canonicalStablecoin.balanceOf(address(this));
    }

    function badDebtRecoveryStatus() external view returns (uint256 outstanding, uint256 recovered, MarketState state) {
        return (badDebt, totalBadDebtRecovered, marketState);
    }

    /// @notice Add canonical stablecoin to cover market-local bad debt.
    /// Recovery is capped at the recorded deficit and never touches borrower
    /// collateral or another market's accounting.
    function recoverBadDebt(uint256 amount) external nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (badDebt == 0) revert NoBadDebtToRecover();
        if (amount > badDebt) revert BadDebtRecoveryExceeded();
        canonicalStablecoin.safeTransferFrom(msg.sender, address(this), amount);
        badDebt -= amount;
        totalBadDebtRecovered += amount;
        emit BadDebtRecovered(msg.sender, amount, badDebt);
        if (badDebt == 0 && _detectedImpairment() == ImpairmentReason.None) {
            if (marketState != MarketState.Active) {
                marketState = MarketState.Active;
                impairmentReason = ImpairmentReason.None;
                governanceImpairmentReason = bytes32(0);
                emit MarketStateChanged(MarketState.Active);
                emit MarketImpairmentChanged(MarketState.Active, ImpairmentReason.None);
            }
        }
    }

    function totalAssets() public view returns (uint256) {
        return cashLiquidity() + totalPrincipal + totalInterestAccrued + _pendingMarketInterest();
    }

    function utilizationBps() public view returns (uint256) {
        uint256 debt = totalPrincipal + _pendingMarketInterest();
        uint256 assets = cashLiquidity() + debt;
        return assets == 0 ? 0 : (debt * 10_000) / assets;
    }

    function currentBorrowRateBps() public view returns (uint256) {
        uint256 utilization = utilizationBps();
        uint256 wholePercent = utilization / 100;
        uint256 rate = annualInterestBps + (wholePercent * RATE_SLOPE_BPS) / 100;
        return rate > MAX_RATE_BPS ? MAX_RATE_BPS : rate;
    }

    function setMarketState(MarketState state) external onlyRiskGovernance {
        _setMarketState(state, bytes32(0));
    }

    function setMarketState(MarketState state, bytes32 reason) external onlyRiskGovernance {
        _setMarketState(state, reason);
    }

    function _setMarketState(MarketState state, bytes32 reason) internal {
        if (state == MarketState.Impaired) {
            _setImpaired(ImpairmentReason.Governance);
            governanceImpairmentReason = reason;
        } else {
            _recoverMarket();
        }
        emit EmergencyMarketStateChanged(state, state == MarketState.Impaired ? reason : bytes32(0));
    }

    function scheduleRiskParameter(RiskParameter parameter, uint256 value, address targetOracle)
        external
        onlyRiskGovernance
        returns (bytes32 actionId)
    {
        _validateRiskParameter(parameter, value, targetOracle);
        uint256 eta = block.timestamp + governanceDelay;
        pendingRiskChanges[parameter] =
            PendingRiskChange({value: value, targetOracle: targetOracle, eta: eta, exists: true});
        actionId = keccak256(abi.encode(marketId, parameter, value, targetOracle, eta));
        emit RiskChangeScheduled(parameter, value, targetOracle, eta);
    }

    function cancelRiskParameter(RiskParameter parameter) external onlyRiskGovernance {
        if (!pendingRiskChanges[parameter].exists) revert NoPendingRiskChange();
        delete pendingRiskChanges[parameter];
        emit RiskChangeCancelled(parameter);
    }

    function executeRiskParameter(RiskParameter parameter) external onlyRiskGovernance {
        PendingRiskChange memory change = pendingRiskChanges[parameter];
        if (!change.exists) revert NoPendingRiskChange();
        if (block.timestamp < change.eta) revert TimelockNotExpired();
        if (parameter == RiskParameter.LiquidationThresholdBps) {
            liquidationThresholdBps = change.value;
        } else if (parameter == RiskParameter.AnnualInterestBps) {
            annualInterestBps = change.value;
        } else if (parameter == RiskParameter.MaxPriceAge) {
            maxPriceAge = change.value;
        } else if (parameter == RiskParameter.AuctionDuration) {
            auctionDuration = change.value;
        } else if (parameter == RiskParameter.MaxAuctionDiscountBps) {
            maxAuctionDiscountBps = change.value;
        } else {
            oracle = AggregatorV3Interface(change.targetOracle);
            oracleDecimals = oracle.decimals();
        }
        delete pendingRiskChanges[parameter];
        emit RiskChangeActivated(parameter, change.value, change.targetOracle);
    }

    function _validateRiskParameter(RiskParameter parameter, uint256 value, address targetOracle) internal view {
        if (parameter == RiskParameter.Reserved0) {
            revert InvalidMarketParameters();
        } else if (parameter == RiskParameter.LiquidationThresholdBps) {
            if (value <= 1_000 || value > 9_500) revert InvalidMarketParameters();
        } else if (parameter == RiskParameter.AnnualInterestBps) {
            if (value > 5_000) revert InvalidMarketParameters();
        } else if (parameter == RiskParameter.MaxPriceAge) {
            if (value < 60 || value > 7 days) revert InvalidMarketParameters();
        } else if (parameter == RiskParameter.AuctionDuration) {
            if (value < 1 hours || value > 7 days) revert InvalidMarketParameters();
        } else if (parameter == RiskParameter.MaxAuctionDiscountBps) {
            if (value > 2_000) revert InvalidMarketParameters();
        } else {
            if (targetOracle == address(0) || targetOracle.code.length == 0) revert InvalidMarketParameters();
            try AggregatorV3Interface(targetOracle).decimals() returns (uint8 decimals) {
                if (decimals > 36) revert InvalidMarketParameters();
            } catch {
                revert InvalidMarketParameters();
            }
        }
    }

    /// @notice Re-evaluate this market's oracle and collateral transfer safety.
    /// Anyone may publish an observed impairment, but recovery remains governed.
    function refreshMarketState() external {
        _syncImpairment();
    }

    /// @notice Restore an impaired market only after all required safety checks pass.
    function recoverMarket() external onlyRiskGovernance {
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
        oracleHealthy = detected != ImpairmentReason.InvalidOracle && detected != ImpairmentReason.OracleUnavailable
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

    /// @notice Return borrowers with currently deposited collateral.
    function getBorrowers() external view returns (address[] memory activeBorrowers) {
        uint256 activeCount;
        for (uint256 i; i < borrowers.length; ++i) {
            if (positions[borrowers[i]].collateral > 0) activeCount++;
        }

        activeBorrowers = new address[](activeCount);
        uint256 activeIndex;
        for (uint256 i; i < borrowers.length; ++i) {
            if (positions[borrowers[i]].collateral > 0) {
                activeBorrowers[activeIndex++] = borrowers[i];
            }
        }
    }

    function pendingInterest(address borrower) public view returns (uint256) {
        Position storage position = positions[borrower];
        if (position.principal == 0) return 0;
        uint256 rate = position.rateBps == 0 ? annualInterestBps : position.rateBps;
        return (position.principal * rate * (block.timestamp - position.lastAccrual)) / (10_000 * YEAR);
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
        uint256 maxDebt = (collateralValue(borrower) * effectiveBorrowLtvBps(borrower)) / 10_000;
        uint256 debt = debtWithInterest(borrower);
        return maxDebt > debt ? maxDebt - debt : 0;
    }

    function previewDepositBorrow(address borrower, uint256 collateralAmount)
        external
        view
        returns (uint256 capacity, uint256 fundedNow, uint256 pendingAfter)
    {
        uint256 collateral = positions[borrower].collateral + collateralAmount;
        uint256 maxDebt = (_valueUsdc(collateral) * effectiveBorrowLtvBps(borrower)) / 10_000;
        uint256 debt = debtWithInterest(borrower);
        uint256 totalCapacity = maxDebt > debt ? maxDebt - debt : 0;
        uint256 existingPending = pendingBorrow[borrower];
        capacity = totalCapacity > existingPending ? totalCapacity - existingPending : 0;
        uint256 cash = cashLiquidity();
        fundedNow = capacity < cash ? capacity : cash;
        pendingAfter = capacity - fundedNow;
    }

    function safetyMarginBps(address borrower) public view returns (uint256) {
        return _safetyMarginSet[borrower] ? _safetyMarginBps[borrower] : 1_500;
    }

    function effectiveBorrowLtvBps(address borrower) public view returns (uint256) {
        uint256 margin = safetyMarginBps(borrower);
        return liquidationThresholdBps > margin ? liquidationThresholdBps - margin : 0;
    }

    function setSafetyMarginBps(uint256 marginBps) external {
        if (liquidationThresholdBps <= marginBps + 1_000) revert InvalidMarketParameters();
        _safetyMarginBps[msg.sender] = marginBps;
        _safetyMarginSet[msg.sender] = true;
        emit SafetyMarginUpdated(msg.sender, marginBps);
        _refreshPendingBorrow(msg.sender);
    }

    function liquidationPrice(address borrower) public view returns (uint256) {
        Position storage position = positions[borrower];
        uint256 debt = debtWithInterest(borrower);
        if (position.collateral == 0 || debt == 0) return 0;
        uint256 debtAtOracleDecimals = debt * 100;
        if (oracleDecimals > 8) debtAtOracleDecimals *= 10 ** (oracleDecimals - 8);
        else debtAtOracleDecimals /= 10 ** (8 - oracleDecimals);
        return Math.mulDiv(
            debtAtOracleDecimals, 10_000 * (10 ** assetDecimals), position.collateral * liquidationThresholdBps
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

    function estimatedImmediateMatch(uint256 amount) external view returns (uint256 matched, uint256 waiting) {
        matched = amount < totalPendingBorrow ? amount : totalPendingBorrow;
        waiting = amount - matched;
    }

    // ---- Bounded Dutch Auction liquidation ----

    function startAuction(address borrower, uint256 collateralAmount)
        external
        nonReentrant
        returns (uint256 auctionId)
    {
        _syncImpairment();
        _requireActive();
        _requireTransfersLive();
        if (borrower == address(0) || collateralAmount == 0) revert InvalidAuctionAmount();
        Position storage position = positions[borrower];
        if (collateralAmount > position.collateral) revert InvalidAuctionAmount();
        _accrueMarket();
        _accrue(borrower);
        if (debtWithInterest(borrower) == 0 || healthFactor(borrower) >= HEALTH_FACTOR_SCALE) {
            revert PositionHealthy();
        }
        uint256 existing = activeAuctionId[borrower];
        if (existing != 0 && auctions[existing].active) revert AuctionAlreadyActive();

        auctionId = nextAuctionId++;
        uint256 startPrice = _price();
        auctions[auctionId] = Auction({
            borrower: borrower,
            initialCollateral: collateralAmount,
            collateralRemaining: collateralAmount,
            debtRemaining: debtWithInterest(borrower),
            startPrice: startPrice,
            startTime: block.timestamp,
            endTime: block.timestamp + auctionDuration,
            maxDiscountBps: maxAuctionDiscountBps,
            active: true
        });
        activeAuctionId[borrower] = auctionId;
        emit AuctionStarted(
            auctionId,
            borrower,
            collateralAmount,
            debtWithInterest(borrower),
            startPrice,
            block.timestamp + auctionDuration,
            maxAuctionDiscountBps
        );
    }

    function auctionPrice(uint256 auctionId) public view returns (uint256) {
        Auction storage auction = auctions[auctionId];
        if (auction.borrower == address(0)) revert AuctionNotFound();
        if (block.timestamp <= auction.startTime) return auction.startPrice;
        uint256 elapsed = block.timestamp >= auction.endTime
            ? auction.endTime - auction.startTime
            : block.timestamp - auction.startTime;
        uint256 duration = auction.endTime - auction.startTime;
        uint256 discount = (auction.maxDiscountBps * elapsed) / duration;
        return (auction.startPrice * (10_000 - discount)) / 10_000;
    }

    function getAuction(uint256 auctionId)
        external
        view
        returns (
            address borrower,
            uint256 initialCollateral,
            uint256 collateralRemaining,
            uint256 debtRemaining,
            uint256 startPrice,
            uint256 startTime,
            uint256 endTime,
            uint256 maxDiscountBps,
            uint256 currentPrice,
            bool active
        )
    {
        Auction storage auction = auctions[auctionId];
        if (auction.borrower == address(0)) revert AuctionNotFound();
        borrower = auction.borrower;
        initialCollateral = auction.initialCollateral;
        collateralRemaining = auction.collateralRemaining;
        debtRemaining = auction.debtRemaining;
        startPrice = auction.startPrice;
        startTime = auction.startTime;
        endTime = auction.endTime;
        maxDiscountBps = auction.maxDiscountBps;
        currentPrice = auctionPrice(auctionId);
        active = auction.active;
    }

    function buyAuction(uint256 auctionId, uint256 collateralAmount) external nonReentrant {
        Auction storage auction = auctions[auctionId];
        if (auction.borrower == address(0)) revert AuctionNotFound();
        if (!auction.active) revert AuctionNotActive();
        if (block.timestamp >= auction.endTime) revert AuctionHasExpired();
        if (_detectedImpairment() != ImpairmentReason.None || marketState != MarketState.Active) {
            revert AuctionSettlementBlocked();
        }
        if (collateralAmount == 0 || collateralAmount > auction.collateralRemaining) {
            revert InvalidAuctionAmount();
        }
        _accrueMarket();
        _accrue(auction.borrower);
        Position storage position = positions[auction.borrower];
        uint256 debt = debtWithInterest(auction.borrower);
        if (debt == 0 || healthFactor(auction.borrower) >= HEALTH_FACTOR_SCALE) revert AuctionNotActive();
        uint256 priceNow = auctionPrice(auctionId);
        uint256 payment = _valueUsdcAtPrice(collateralAmount, priceNow);
        if (payment == 0) revert InvalidAuctionAmount();
        if (payment > debt) revert AuctionBoundsExceeded();
        if (debt - payment <= 1) payment = debt;

        position.collateral -= collateralAmount;
        _applyLiquidationPayment(position, payment);
        auction.collateralRemaining -= collateralAmount;
        auction.debtRemaining = debt - payment;
        canonicalStablecoin.safeTransferFrom(msg.sender, address(this), payment);
        eligibleAsset.safeTransfer(msg.sender, collateralAmount);

        if (auction.collateralRemaining == 0 && auction.debtRemaining > 0) {
            _recordBadDebt(auctionId, auction.borrower, auction.debtRemaining, auction.collateralRemaining);
            auction.debtRemaining = 0;
        }
        if (
            auction.debtRemaining == 0 || auction.collateralRemaining == 0
                || healthFactor(auction.borrower) >= HEALTH_FACTOR_SCALE
        ) {
            auction.active = false;
            activeAuctionId[auction.borrower] = 0;
        }
        emit AuctionSettled(auctionId, auction.borrower, msg.sender, collateralAmount, payment);
    }

    function expireAuction(uint256 auctionId) external {
        Auction storage auction = auctions[auctionId];
        if (auction.borrower == address(0)) revert AuctionNotFound();
        if (!auction.active) revert AuctionNotActive();
        if (block.timestamp < auction.endTime) revert TimelockNotExpired();
        _accrueMarket();
        _accrue(auction.borrower);
        uint256 residualDebt = debtWithInterest(auction.borrower);
        // Once an auction expires and debt is written off, no collateral from
        // that position may become withdrawable after recovery.
        uint256 escrowedCollateral = positions[auction.borrower].collateral;
        positions[auction.borrower].collateral -= escrowedCollateral;
        auction.collateralRemaining = 0;
        if (residualDebt > 0) {
            _recordBadDebt(auctionId, auction.borrower, residualDebt, escrowedCollateral);
        }
        auction.debtRemaining = 0;
        auction.active = false;
        activeAuctionId[auction.borrower] = 0;
        emit AuctionExpired(auctionId, auction.borrower);
    }

    function _applyLiquidationPayment(Position storage position, uint256 payment) internal {
        uint256 toInterest = payment > position.interest ? position.interest : payment;
        position.interest -= toInterest;
        _reduceInterestAccounting(toInterest);
        uint256 toPrincipal = payment - toInterest;
        position.principal -= toPrincipal;
        totalPrincipal -= toPrincipal;
    }

    function _recordBadDebt(uint256 auctionId, address borrower, uint256 amount, uint256 collateralRemaining) internal {
        Position storage position = positions[borrower];
        uint256 interestWrittenOff = amount > position.interest ? position.interest : amount;
        uint256 principalWrittenOff = amount - interestWrittenOff;
        if (principalWrittenOff > position.principal) {
            principalWrittenOff = position.principal;
        }
        position.interest -= interestWrittenOff;
        position.principal -= principalWrittenOff;
        position.lastAccrual = block.timestamp;
        _reduceInterestAccounting(interestWrittenOff);
        totalPrincipal -= principalWrittenOff;
        badDebt += amount;
        totalBadDebtRecorded += amount;
        marketState = MarketState.Recovery;
        impairmentReason = ImpairmentReason.None;
        governanceImpairmentReason = bytes32(0);
        emit MarketStateChanged(MarketState.Recovery);
        emit BadDebtRecorded(auctionId, borrower, amount, collateralRemaining);
    }

    function _reduceInterestAccounting(uint256 amount) internal {
        totalInterestAccrued = amount >= totalInterestAccrued ? 0 : totalInterestAccrued - amount;
    }

    // ---- Borrower lifecycle ----

    function deposit(uint256 amount) external nonReentrant {
        _deposit(msg.sender, amount);
    }

    function depositAndBorrow(uint256 amount, uint256 requestedBorrow) external nonReentrant {
        _deposit(msg.sender, amount);
        _requestBorrow(msg.sender, requestedBorrow);
        _matchPendingBorrowers();
    }

    function depositAndBorrowFor(address borrower, uint256 amount, uint256 requestedBorrow)
        external
        nonReentrant
    {
        if (msg.sender != assetDiscoveryRegistry) revert UnauthorizedCaller();
        _depositTransferred(borrower, amount);
        _requestBorrow(borrower, requestedBorrow);
        _matchPendingBorrowers();
    }

    function _deposit(address borrower, uint256 amount) internal {
        _syncImpairment();
        _requireActive();
        if (amount == 0) revert ZeroAmount();
        _price();
        _requireTransfersLive();
        _trackBorrower(borrower);
        positions[borrower].collateral += amount;
        eligibleAsset.safeTransferFrom(borrower, address(this), amount);
        emit Deposited(borrower, amount);
    }

    function _depositTransferred(address borrower, uint256 amount) internal {
        _syncImpairment();
        _requireActive();
        if (amount == 0) revert ZeroAmount();
        _price();
        _requireTransfersLive();
        _trackBorrower(borrower);
        positions[borrower].collateral += amount;
        emit Deposited(borrower, amount);
    }

    function _trackBorrower(address borrower) internal {
        if (borrowerTracked[borrower]) return;
        borrowerTracked[borrower] = true;
        borrowers.push(borrower);
    }

    function _requestBorrow(address borrower, uint256 requestedBorrow) internal {
        _accrueMarket();
        _accrue(borrower);
        uint256 capacity = maxBorrowable(borrower);
        uint256 alreadyPending = pendingBorrow[borrower];
        uint256 additionalCapacity = capacity > alreadyPending ? capacity - alreadyPending : 0;
        uint256 requested = requestedBorrow == type(uint256).max ? additionalCapacity : requestedBorrow;
        if (requested > additionalCapacity) requested = additionalCapacity;
        if (requested > 0) {
            pendingBorrow[borrower] += requested;
            totalPendingBorrow += requested;
            _enqueuePendingBorrower(borrower);
        }
        emit BorrowRequestUpdated(borrower, pendingBorrow[borrower]);
    }

    function _enqueuePendingBorrower(address borrower) internal {
        if (!pendingBorrowQueued[borrower]) {
            pendingBorrowQueued[borrower] = true;
            pendingBorrowQueue.push(borrower);
        }
    }

    function _matchPendingBorrowers() internal {
        while (pendingBorrowHead < pendingBorrowQueue.length && cashLiquidity() > 0) {
            address borrower = pendingBorrowQueue[pendingBorrowHead];
            uint256 requested = pendingBorrow[borrower];
            if (requested == 0) {
                pendingBorrowQueued[borrower] = false;
                ++pendingBorrowHead;
                continue;
            }
            _accrue(borrower);
            uint256 capacity = maxBorrowable(borrower);
            if (requested > capacity) {
                totalPendingBorrow -= requested - capacity;
                requested = capacity;
                pendingBorrow[borrower] = capacity;
                emit BorrowRequestUpdated(borrower, capacity);
            }
            if (requested == 0) {
                pendingBorrowQueued[borrower] = false;
                ++pendingBorrowHead;
                continue;
            }
            uint256 amount = requested < cashLiquidity() ? requested : cashLiquidity();
            pendingBorrow[borrower] = requested - amount;
            totalPendingBorrow -= amount;
            positions[borrower].principal += amount;
            totalPrincipal += amount;
            positions[borrower].rateBps = currentBorrowRateBps();
            canonicalStablecoin.safeTransfer(borrower, amount);
            emit Borrowed(borrower, amount);
            emit BorrowRequestUpdated(borrower, pendingBorrow[borrower]);
            if (pendingBorrow[borrower] == 0) {
                pendingBorrowQueued[borrower] = false;
                ++pendingBorrowHead;
            }
        }
        _checkpointRate();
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
        _accrueMarket();
        _accrue(msg.sender);
        if (amount > maxBorrowable(msg.sender)) revert ExceedsEffectiveBorrowLTV();
        if (amount > canonicalStablecoin.balanceOf(address(this))) revert InsufficientLiquidity();
        uint256 pending = pendingBorrow[msg.sender];
        if (pending > 0) {
            uint256 reduction = amount < pending ? amount : pending;
            pendingBorrow[msg.sender] = pending - reduction;
            totalPendingBorrow -= reduction;
            emit BorrowRequestUpdated(msg.sender, pendingBorrow[msg.sender]);
        }
        positions[msg.sender].principal += amount;
        totalPrincipal += amount;
        positions[msg.sender].rateBps = currentBorrowRateBps();
        canonicalStablecoin.safeTransfer(msg.sender, amount);
        _checkpointRate();
        emit Borrowed(msg.sender, amount);
    }

    function repay(uint256 amount) external nonReentrant {
        _repay(amount, true);
    }

    function repayOnly(uint256 amount) external nonReentrant {
        _repay(amount, false);
    }

    function _repay(uint256 amount, bool withdrawCollateral) internal {
        if (amount == 0) revert ZeroAmount();
        _accrueMarket();
        _accrue(msg.sender);
        Position storage position = positions[msg.sender];
        uint256 totalOwed = position.principal + position.interest;
        if (amount == type(uint256).max) amount = totalOwed;
        if (amount == 0) revert ZeroAmount();
        if (amount > totalOwed) revert Overpayment();
        uint256 toInterest = amount > position.interest ? position.interest : amount;
        position.interest -= toInterest;
        _reduceInterestAccounting(toInterest);
        position.principal -= amount - toInterest;
        totalPrincipal -= amount - toInterest;
        canonicalStablecoin.safeTransferFrom(msg.sender, address(this), amount);
        if (withdrawCollateral) {
            uint256 collateralToReturn =
                amount == totalOwed ? position.collateral : Math.mulDiv(position.collateral, amount, totalOwed);
            if (collateralToReturn > 0 && _transfersLive()) {
                position.collateral -= collateralToReturn;
                if (pendingBorrow[msg.sender] > 0) _refreshPendingBorrow(msg.sender);
                eligibleAsset.safeTransfer(msg.sender, collateralToReturn);
                emit Withdrawn(msg.sender, collateralToReturn);
            }
        }
        _matchPendingBorrowers();
        _checkpointRate();
        emit Repaid(msg.sender, amount);
    }

    function withdraw(uint256 amount) external nonReentrant {
        _withdraw(msg.sender, amount);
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
        if (amount == type(uint256).max) {
            amount = _maxSafeWithdrawable(borrower);
        }
        if (amount > position.collateral) revert ZeroAmount();
        _requireTransfersLive();
        uint256 remainingValueUsd8 = _valueUsd8(position.collateral - amount);
        uint256 debt = debtWithInterest(borrower);
        if (debt > 0 && remainingValueUsd8 * liquidationThresholdBps < debt * 100 * 10_000) {
            revert WouldBreachLiquidationThreshold();
        }
        position.collateral -= amount;
        _refreshPendingBorrow(borrower);
        eligibleAsset.safeTransfer(borrower, amount);
        emit Withdrawn(borrower, amount);
    }

    function _maxSafeWithdrawable(address borrower) internal view returns (uint256) {
        Position storage position = positions[borrower];
        uint256 debt = debtWithInterest(borrower);
        if (debt == 0) return position.collateral;

        uint256 requiredValueUsd8 = _ceilDiv(debt * 100 * 10_000, effectiveBorrowLtvBps(borrower));
        uint256 requiredValueAtOracleDecimals = oracleDecimals > 8
            ? requiredValueUsd8 * 10 ** (oracleDecimals - 8)
            : _ceilDiv(requiredValueUsd8, 10 ** (8 - oracleDecimals));
        uint256 requiredCollateral =
            _ceilDiv(requiredValueAtOracleDecimals * 10 ** assetDecimals, _price());
        return requiredCollateral >= position.collateral ? 0 : position.collateral - requiredCollateral;
    }

    function _ceilDiv(uint256 numerator, uint256 denominator) internal pure returns (uint256) {
        return (numerator + denominator - 1) / denominator;
    }

    function _refreshPendingBorrow(address borrower) internal {
        uint256 requested = pendingBorrow[borrower];
        uint256 capacity = maxBorrowable(borrower);
        if (requested > 0) {
            if (requested > capacity) {
                totalPendingBorrow -= requested - capacity;
                pendingBorrow[borrower] = capacity;
                emit BorrowRequestUpdated(borrower, capacity);
            } else if (capacity > requested) {
                _requestBorrow(borrower, type(uint256).max);
            }
        }
    }

    function _requireActive() internal view {
        // State-changing entry points call _syncImpairment before this check.
        // Keep this helper view so read-only callers cannot mutate state.
        if (!IAssetDiscoveryRegistry(assetDiscoveryRegistry).isEligibleMarket(address(this)) || marketState != MarketState.Active) {
            if (impairmentReason == ImpairmentReason.CollateralTransfersPaused) {
                revert CollateralTransfersPaused();
            }
            revert MarketNotActive();
        }
    }

    modifier onlyRiskGovernance() {
        if (msg.sender != riskGovernance) revert NotRiskGovernance();
        _;
    }

    function _authorizeUpgrade(address) internal override onlyRiskGovernance {}

    function _accrue(address borrower) internal {
        Position storage position = positions[borrower];
        uint256 pending = pendingInterest(borrower);
        if (pending > 0) position.interest += pending;
        position.lastAccrual = block.timestamp;
    }

    function _pendingMarketInterest() internal view returns (uint256) {
        if (totalPrincipal == 0) return 0;
        return (totalPrincipal * lastRateBps * (block.timestamp - lastMarketAccrual)) / (10_000 * YEAR);
    }

    function _accrueMarket() internal {
        uint256 pending = _pendingMarketInterest();
        if (pending > 0) totalInterestAccrued += pending;
        lastMarketAccrual = block.timestamp;
    }

    function _checkpointRate() internal {
        uint256 utilization = utilizationBps();
        uint256 rate = currentBorrowRateBps();
        lastUtilizationBps = utilization;
        lastRateBps = rate;
        rateSnapshot = RateSnapshot(utilization, rate, block.timestamp);
        emit RateSnapshotUpdated(utilization, rate, block.timestamp);
    }

    function _valueUsdc(uint256 amount) internal view returns (uint256) {
        return _valueUsd8(amount) / 100;
    }

    function _valueUsdcAtPrice(uint256 amount, uint256 priceAtOracleDecimals) internal view returns (uint256) {
        uint256 valueAtOracleDecimals = Math.mulDiv(amount, priceAtOracleDecimals, 10 ** assetDecimals);
        if (oracleDecimals > 8) valueAtOracleDecimals /= 10 ** (oracleDecimals - 8);
        else valueAtOracleDecimals *= 10 ** (8 - oracleDecimals);
        return valueAtOracleDecimals / 100;
    }

    function _valueUsd8(uint256 amount) internal view returns (uint256) {
        if (amount == 0) return 0;
        uint256 valueAtOracleDecimals = Math.mulDiv(amount, _price(), 10 ** assetDecimals);
        if (oracleDecimals > 8) return valueAtOracleDecimals / 10 ** (oracleDecimals - 8);
        return valueAtOracleDecimals * 10 ** (8 - oracleDecimals);
    }

    function _validateOracleLiveness() internal view {
        try oracle.latestRoundData() returns (
            uint80 roundId, int256 answer, uint256, uint256 updatedAt, uint80 answeredInRound
        ) {
            if (answer <= 0 || answeredInRound < roundId || updatedAt == 0 || updatedAt > block.timestamp) {
                revert InvalidPrice();
            }
        } catch {
            revert InvalidPrice();
        }
    }

    function _price() internal view returns (uint256) {
        try oracle.latestRoundData() returns (
            uint80 roundId, int256 answer, uint256, uint256 updatedAt, uint80 answeredInRound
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
        if (!_transfersLive()) revert CollateralTransfersPaused();
    }

    function _transfersLive() internal view returns (bool) {
        try IPausable(address(eligibleAsset)).paused() returns (bool paused) {
            return !paused;
        } catch {}
        return true;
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
            uint80 roundId, int256 answer, uint256, uint256 updatedAt, uint80 answeredInRound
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
        if (reason != ImpairmentReason.Governance) governanceImpairmentReason = bytes32(0);
        emit MarketStateChanged(MarketState.Impaired);
        emit MarketImpairmentChanged(MarketState.Impaired, reason);
    }

    function _recoverMarket() internal {
        if (badDebt != 0) revert MarketNotActive();
        if (_detectedImpairment() != ImpairmentReason.None) revert MarketNotActive();
        if (marketState == MarketState.Active) return;
        marketState = MarketState.Active;
        impairmentReason = ImpairmentReason.None;
        governanceImpairmentReason = bytes32(0);
        emit MarketStateChanged(MarketState.Active);
        emit MarketImpairmentChanged(MarketState.Active, ImpairmentReason.None);
    }
}
