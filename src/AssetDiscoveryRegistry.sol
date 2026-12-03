// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";

interface IIsolatedMarket {
    function eligibleAsset() external view returns (address);
    function canonicalStablecoin() external view returns (address);
    function oracle() external view returns (address);
    function eligibleAssetApproved() external view returns (bool);
    function assetDiscoveryRegistry() external view returns (address);
    function riskGovernance() external view returns (address);
    function approveEligibleAsset() external;
}

/// @notice On-chain record of off-chain Asset Discovery and governed eligibility.
/// Discovery metadata is informational; only an approved and activated record is
/// an Eligible Asset with an Isolated Market.
contract AssetDiscoveryRegistry {
    enum AssetStatus {
        Unknown,
        Discovered,
        PendingReview,
        Approved,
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

    address public immutable riskGovernance;
    uint256 public immutable governanceDelay;
    mapping(bytes32 => DiscoveryRecord) public discoveryRecords;
    mapping(address => bytes32) public discoveryIdOf;
    mapping(address => AssetStatus) public assetStatus;
    mapping(address => address) public oracleOf;
    mapping(address => address) public marketOf;
    mapping(address => AssetStatus) public marketStatus;

    struct PendingApproval {
        address oracle;
        uint256 eta;
        bool exists;
    }

    struct PendingRevocation {
        bytes32 reason;
        uint256 eta;
        bool exists;
    }
    mapping(address => PendingApproval) public pendingApprovals;
    mapping(address => PendingRevocation) public pendingRevocations;
    address public immutable canonicalStablecoin;
    address[] private activatedAssets;
    address[] private activatedMarkets;

    event AssetDiscovered(
        bytes32 indexed discoveryId, address indexed asset, string symbol, string name, string metadataUri
    );
    event AssetReviewStatusChanged(address indexed asset, AssetStatus indexed status);
    event EligibleAssetApproved(address indexed asset, address indexed oracle);
    event MarketActivated(address indexed asset, address indexed market);
    event EligibleAssetRevoked(address indexed asset, bytes32 indexed reason);

    error InvalidDiscovery();
    error DuplicateDiscovery();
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

    /// @notice Import an Asset Discovery candidate. This never approves collateral.
    function recordDiscovery(
        bytes32 discoveryId,
        address asset,
        string calldata symbol,
        string calldata name,
        string calldata metadataUri
    ) external {
        if (discoveryId == bytes32(0) || asset == address(0) || bytes(symbol).length == 0) {
            revert InvalidDiscovery();
        }
        if (discoveryRecords[discoveryId].asset != address(0) || discoveryIdOf[asset] != bytes32(0)) {
            revert DuplicateDiscovery();
        }
        (bool metadataCallSucceeded, bytes memory metadataResult) =
            asset.staticcall(abi.encodeWithSelector(IERC20Metadata.decimals.selector));
        if (!metadataCallSucceeded || metadataResult.length < 32 || abi.decode(metadataResult, (uint8)) > 36) {
            revert InvalidDiscovery();
        }
        discoveryRecords[discoveryId] = DiscoveryRecord(discoveryId, asset, symbol, name, metadataUri, block.timestamp);
        discoveryIdOf[asset] = discoveryId;
        assetStatus[asset] = AssetStatus.Discovered;
        emit AssetDiscovered(discoveryId, asset, symbol, name, metadataUri);
    }

    function setReviewStatus(address asset, AssetStatus status) external onlyRiskGovernance {
        if (discoveryIdOf[asset] == bytes32(0) || status != AssetStatus.PendingReview) {
            revert InvalidStatus();
        }
        if (assetStatus[asset] != AssetStatus.Discovered) revert InvalidStatus();
        assetStatus[asset] = status;
        emit AssetReviewStatusChanged(asset, status);
    }

    /// @notice Governance approval is distinct from discovery and activation.
    function approveAsset(address asset, address oracle_) external onlyRiskGovernance {
        if (discoveryIdOf[asset] == bytes32(0)) revert UnknownAsset();
        if (assetStatus[asset] != AssetStatus.Discovered && assetStatus[asset] != AssetStatus.PendingReview) {
            revert InvalidStatus();
        }
        if (oracle_ == address(0)) revert InvalidMarket();
        uint8 oracleDecimals = _oracleDecimals(oracle_);
        if (oracleDecimals > 36) revert InvalidMarket();
        pendingApprovals[asset] = PendingApproval(oracle_, block.timestamp + governanceDelay, true);
    }

    function executeAssetApproval(address asset) external onlyRiskGovernance {
        PendingApproval memory pending = pendingApprovals[asset];
        if (!pending.exists) revert InvalidStatus();
        if (block.timestamp < pending.eta) revert TimelockNotExpired(pending.eta);
        oracleOf[asset] = pending.oracle;
        assetStatus[asset] = AssetStatus.Approved;
        delete pendingApprovals[asset];
        emit EligibleAssetApproved(asset, pending.oracle);
    }

    /// @notice Attach exactly one already-created isolated market to an approval.
    function activateMarket(address asset, address market) external onlyRiskGovernance {
        if (assetStatus[asset] != AssetStatus.Approved || market == address(0)) revert InvalidMarket();
        if (marketOf[asset] != address(0) || marketStatus[market] != AssetStatus.Unknown) {
            revert DuplicateMarket();
        }
        IIsolatedMarket isolatedMarket = IIsolatedMarket(market);
        if (
            isolatedMarket.eligibleAsset() != asset || isolatedMarket.canonicalStablecoin() != canonicalStablecoin
                || isolatedMarket.oracle() != oracleOf[asset]
                || isolatedMarket.assetDiscoveryRegistry() != address(this)
                || isolatedMarket.riskGovernance() != riskGovernance || isolatedMarket.eligibleAssetApproved()
        ) {
            revert InvalidMarket();
        }
        isolatedMarket.approveEligibleAsset();
        marketOf[asset] = market;
        marketStatus[market] = AssetStatus.Active;
        assetStatus[asset] = AssetStatus.Active;
        activatedAssets.push(asset);
        activatedMarkets.push(market);
        emit MarketActivated(asset, market);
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
        if (assetStatus[asset] != AssetStatus.Active && assetStatus[asset] != AssetStatus.Approved) {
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
        return assetStatus[asset] == AssetStatus.Active && marketOf[asset] != address(0);
    }

    function isEligibleMarket(address market) public view returns (bool) {
        return marketStatus[market] == AssetStatus.Active;
    }

    function _oracleDecimals(address oracle_) private view returns (uint8 decimals) {
        (bool ok, bytes memory result) = oracle_.staticcall(abi.encodeWithSignature("decimals()"));
        if (!ok || result.length < 32) revert InvalidMarket();
        decimals = abi.decode(result, (uint8));
    }
}
