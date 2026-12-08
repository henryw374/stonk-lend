// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

interface IIsolatedMarket {
    function eligibleAsset() external view returns (address);
    function canonicalStablecoin() external view returns (address);
    function oracle() external view returns (address);
    function assetDiscoveryRegistry() external view returns (address);
    function riskGovernance() external view returns (address);
}

interface IStonkLendFactory {
    function deployMarket(address asset, address stablecoin, address oracle, address registry)
        external
        returns (address market);
}

interface IStonkLendActions {
    function depositAndBorrowFor(address borrower, uint256 collateralAmount, uint256 requestedBorrow) external;
    function supplyFor(address provider, uint256 amount) external;
}

/// @notice Onchain catalog and lifecycle registry for Base B20 tokenized equities.
/// Any cataloged Base B20 asset paired with its Chainlink NAV feed is automatically
/// eligible and can be permissionlessly deployed and activated on user request.
contract AssetDiscoveryRegistry {
    using SafeERC20 for IERC20;
    enum AssetStatus {
        Unknown,
        Eligible,
        Active,
        Revoked,
        Impaired
    }

    struct DiscoveryRecord {
        bytes32 discoveryId;
        address asset;
        string symbol;
        string name;
        string metadataUri;
        uint256 discoveredAt;
    }

    struct DiscoveryInput {
        bytes32 discoveryId;
        address asset;
        address oracle;
        string symbol;
        string name;
        string metadataUri;
    }

    address public immutable riskGovernance;
    uint256 public immutable governanceDelay;
    address public immutable canonicalStablecoin;
    address public factory;

    mapping(bytes32 => DiscoveryRecord) public discoveryRecords;
    mapping(address => bytes32) public discoveryIdOf;
    mapping(address => AssetStatus) public assetStatus;
    mapping(address => address) public oracleOf;
    mapping(address => address) public marketOf;
    mapping(address => AssetStatus) public marketStatus;

    bytes32 private constant ASSET_DECIMALS_CALL_FAILED = "ASSET_DECIMALS_CALL_FAILED";
    bytes32 private constant ASSET_DECIMALS_MALFORMED = "ASSET_DECIMALS_MALFORMED";
    bytes32 private constant ASSET_DECIMALS_OUT_OF_RANGE = "ASSET_DECIMALS_OUT_OF_RANGE";
    bytes32 private constant ORACLE_DECIMALS_CALL_FAILED = "ORACLE_DECIMALS_CALL_FAILED";
    bytes32 private constant ORACLE_DECIMALS_MALFORMED = "ORACLE_DECIMALS_MALFORMED";
    bytes32 private constant ORACLE_DECIMALS_OUT_OF_RANGE = "ORACLE_DECIMALS_OUT_OF_RANGE";

    struct PendingRevocation {
        bytes32 reason;
        uint256 eta;
        bool exists;
    }

    mapping(address => PendingRevocation) public pendingRevocations;
    address[] private catalogedAssets;
    address[] private activatedAssets;
    address[] private activatedMarkets;

    event FactoryUpdated(address indexed factory);
    event AssetDiscovered(
        bytes32 indexed discoveryId,
        address indexed asset,
        address indexed oracle,
        string symbol,
        string name,
        string metadataUri
    );
    event MarketActivated(address indexed asset, address indexed market);
    event EligibleAssetRevoked(address indexed asset, bytes32 indexed reason);

    error InvalidDiscovery(
        uint256 entryIndex,
        bytes32 discoveryId,
        address asset,
        address oracle,
        string symbol,
        bytes32 reason
    );
    error DuplicateDiscovery(
        uint256 entryIndex, bytes32 discoveryId, address asset, bytes32 existingDiscoveryId, address existingAsset
    );
    error UnknownAsset();
    error InvalidStatus();
    error InvalidMarket();
    error DuplicateMarket();
    error NotRiskGovernance();
    error TimelockNotExpired(uint256 eta);

    constructor(uint256 governanceDelay_, address canonicalStablecoin_) {
        if (canonicalStablecoin_ == address(0)) revert InvalidMarket();
        riskGovernance = msg.sender;
        governanceDelay = governanceDelay_;
        canonicalStablecoin = canonicalStablecoin_;
    }

    modifier onlyRiskGovernance() {
        if (msg.sender != riskGovernance) revert NotRiskGovernance();
        _;
    }

    function setFactory(address factory_) external onlyRiskGovernance {
        if (factory_ == address(0)) revert InvalidMarket();
        factory = factory_;
        emit FactoryUpdated(factory_);
    }

    /// @notice Register a Base B20 asset and its Chainlink NAV feed.
    /// Cataloged assets are immediately eligible for permissionless market activation.
    function recordDiscovery(
        bytes32 discoveryId,
        address asset,
        address oracle_,
        string calldata symbol,
        string calldata name,
        string calldata metadataUri
    ) external onlyRiskGovernance {
        _recordDiscovery(
            0, DiscoveryInput(discoveryId, asset, oracle_, symbol, name, metadataUri)
        );
    }

    /// @notice Batch-register Base B20 catalog entries with their Chainlink NAV feeds.
    function recordDiscoveryBatch(DiscoveryInput[] calldata entries) external onlyRiskGovernance {
        for (uint256 i; i < entries.length; ++i) {
            _recordDiscovery(i, entries[i]);
        }
    }

    function _recordDiscovery(uint256 entryIndex, DiscoveryInput memory entry) internal {
        _validateDiscovery(entryIndex, entry);
        discoveryRecords[entry.discoveryId] = DiscoveryRecord(
            entry.discoveryId, entry.asset, entry.symbol, entry.name, entry.metadataUri, block.timestamp
        );
        discoveryIdOf[entry.asset] = entry.discoveryId;
        oracleOf[entry.asset] = entry.oracle;
        assetStatus[entry.asset] = AssetStatus.Eligible;
        catalogedAssets.push(entry.asset);
        _emitDiscovery(entry);
    }

    function _validateDiscovery(uint256 entryIndex, DiscoveryInput memory entry) internal view {
        if (
            entry.discoveryId == bytes32(0) || entry.asset == address(0) || entry.oracle == address(0)
                || bytes(entry.symbol).length == 0
        ) {
            revert InvalidDiscovery(
                entryIndex, entry.discoveryId, entry.asset, entry.oracle, entry.symbol, "MISSING_REQUIRED_FIELD"
            );
        }
        bytes32 existingDiscoveryId = discoveryIdOf[entry.asset];
        address existingAsset = discoveryRecords[entry.discoveryId].asset;
        if (existingAsset != address(0) || existingDiscoveryId != bytes32(0)) {
            revert DuplicateDiscovery(entryIndex, entry.discoveryId, entry.asset, existingDiscoveryId, existingAsset);
        }
        _validateDecimals(entryIndex, entry, entry.asset, false);
        _validateDecimals(entryIndex, entry, entry.oracle, true);
    }

    function _validateDecimals(uint256 entryIndex, DiscoveryInput memory entry, address target, bool oracle) internal view {
        (bool callSucceeded, bytes memory result) =
            target.staticcall(abi.encodeWithSelector(IERC20Metadata.decimals.selector));
        if (!callSucceeded) {
            revert InvalidDiscovery(
                entryIndex, entry.discoveryId, entry.asset, entry.oracle, entry.symbol,
                oracle ? ORACLE_DECIMALS_CALL_FAILED : ASSET_DECIMALS_CALL_FAILED
            );
        }
        if (result.length < 32) {
            revert InvalidDiscovery(
                entryIndex, entry.discoveryId, entry.asset, entry.oracle, entry.symbol,
                oracle ? ORACLE_DECIMALS_MALFORMED : ASSET_DECIMALS_MALFORMED
            );
        }
        if (abi.decode(result, (uint8)) > 36) {
            revert InvalidDiscovery(
                entryIndex, entry.discoveryId, entry.asset, entry.oracle, entry.symbol,
                oracle ? ORACLE_DECIMALS_OUT_OF_RANGE : ASSET_DECIMALS_OUT_OF_RANGE
            );
        }
    }

    function _emitDiscovery(DiscoveryInput memory entry) internal {
        emit AssetDiscovered(
            entry.discoveryId, entry.asset, entry.oracle, entry.symbol, entry.name, entry.metadataUri
        );
    }

    /// @notice Permissionlessly deploy and activate an Isolated Market for any eligible catalog asset.
    function activateMarket(address asset) external returns (address market) {
        market = _activateMarket(asset);
    }

    function activateAndDepositBorrow(address asset, uint256 collateralAmount, uint256 requestedBorrow)
        external
        returns (address market)
    {
        market = _activateMarket(asset);
        IERC20(asset).safeTransferFrom(msg.sender, market, collateralAmount);
        IStonkLendActions(market).depositAndBorrowFor(msg.sender, collateralAmount, requestedBorrow);
    }

    function activateAndSupply(address asset, uint256 amount) external returns (address market) {
        market = _activateMarket(asset);
        IERC20(canonicalStablecoin).safeTransferFrom(msg.sender, market, amount);
        IStonkLendActions(market).supplyFor(msg.sender, amount);
    }

    function _activateMarket(address asset) internal returns (address market) {
        if (assetStatus[asset] != AssetStatus.Eligible || factory == address(0)) revert InvalidMarket();
        if (marketOf[asset] != address(0)) revert DuplicateMarket();
        assetStatus[asset] = AssetStatus.Active;
        market = IStonkLendFactory(factory).deployMarket(asset, canonicalStablecoin, oracleOf[asset], address(this));
        _attachValidatedMarket(asset, market);
    }

    /// @notice Governance helper to attach an already-deployed Isolated Market to an eligible asset.
    function attachMarket(address asset, address market) external onlyRiskGovernance {
        if (assetStatus[asset] != AssetStatus.Eligible || market == address(0)) revert InvalidMarket();
        if (marketOf[asset] != address(0) || marketStatus[market] != AssetStatus.Unknown) {
            revert DuplicateMarket();
        }
        assetStatus[asset] = AssetStatus.Active;
        _attachValidatedMarket(asset, market);
    }

    function _attachValidatedMarket(address asset, address market) internal {
        IIsolatedMarket isolatedMarket = IIsolatedMarket(market);
        if (
            isolatedMarket.eligibleAsset() != asset || isolatedMarket.canonicalStablecoin() != canonicalStablecoin
                || isolatedMarket.oracle() != oracleOf[asset]
                || isolatedMarket.assetDiscoveryRegistry() != address(this)
                || isolatedMarket.riskGovernance() != riskGovernance
        ) {
            revert InvalidMarket();
        }
        marketOf[asset] = market;
        marketStatus[market] = AssetStatus.Active;
        assetStatus[asset] = AssetStatus.Active;
        activatedAssets.push(asset);
        activatedMarkets.push(market);
        emit MarketActivated(asset, market);
    }

    /// @notice Return the full catalog of Base B20 assets and their current market bindings.
    function getCatalog()
        external
        view
        returns (
            address[] memory assets,
            string[] memory symbols,
            string[] memory names,
            address[] memory oracles,
            address[] memory markets,
            AssetStatus[] memory statuses
        )
    {
        uint256 count = catalogedAssets.length;
        assets = new address[](count);
        symbols = new string[](count);
        names = new string[](count);
        oracles = new address[](count);
        markets = new address[](count);
        statuses = new AssetStatus[](count);
        for (uint256 i; i < count; ++i) {
            address asset = catalogedAssets[i];
            DiscoveryRecord storage record = discoveryRecords[discoveryIdOf[asset]];
            assets[i] = asset;
            symbols[i] = record.symbol;
            names[i] = record.name;
            oracles[i] = oracleOf[asset];
            markets[i] = marketOf[asset];
            statuses[i] = assetStatus[asset];
        }
    }

    /// @notice Return the currently active asset/market pairs for a selector.
    /// Revoked markets remain in history but are omitted from this live view.
    function getActiveMarkets() external view returns (address[] memory assets, address[] memory markets) {
        uint256 activeCount = 0;
        for (uint256 i; i < activatedMarkets.length; ++i) {
            if (marketStatus[activatedMarkets[i]] == AssetStatus.Active) ++activeCount;
        }
        assets = new address[](activeCount);
        markets = new address[](activeCount);
        uint256 cursor = 0;
        for (uint256 i; i < activatedMarkets.length; ++i) {
            if (marketStatus[activatedMarkets[i]] == AssetStatus.Active) {
                assets[cursor] = activatedAssets[i];
                markets[cursor] = activatedMarkets[i];
                ++cursor;
            }
        }
    }

    /// @notice Revocation stops new registry-based market access but never
    /// deletes a market or confiscates existing positions.
    function revokeAsset(address asset, bytes32 reason) external onlyRiskGovernance {
        if (assetStatus[asset] != AssetStatus.Active && assetStatus[asset] != AssetStatus.Eligible) {
            revert InvalidStatus();
        }
        pendingRevocations[asset] = PendingRevocation(reason, block.timestamp + governanceDelay, true);
    }

    function executeAssetRevocation(address asset) external onlyRiskGovernance {
        PendingRevocation memory pending = pendingRevocations[asset];
        if (!pending.exists) revert InvalidStatus();
        if (block.timestamp < pending.eta) revert TimelockNotExpired(pending.eta);
        assetStatus[asset] = AssetStatus.Revoked;
        if (marketOf[asset] != address(0)) marketStatus[marketOf[asset]] = AssetStatus.Revoked;
        delete pendingRevocations[asset];
        emit EligibleAssetRevoked(asset, pending.reason);
    }

    function isEligibleAsset(address asset) public view returns (bool) {
        AssetStatus status = assetStatus[asset];
        return status == AssetStatus.Eligible || status == AssetStatus.Active;
    }

    function isEligibleMarket(address market) public view returns (bool) {
        return marketStatus[market] == AssetStatus.Active;
    }

}
