// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {StonkLend} from "./StonkLend.sol";

interface IMarketRegistry {
    function riskGovernance() external view returns (address);
}

/// @notice Deploys deterministic, upgradeable StonkLend market proxies.
contract StonkLendFactory {
    error InvalidMarket();
    error MarketAlreadyDeployed();
    error NotRiskGovernance();

    address public immutable implementation;
    mapping(bytes32 => address) public marketOf;

    event MarketDeployed(
        bytes32 indexed marketId,
        address indexed market,
        address indexed asset,
        address stablecoin,
        address oracle,
        address registry
    );

    constructor(address implementation_) {
        if (implementation_ == address(0)) revert InvalidMarket();
        implementation = implementation_;
    }

    function marketSalt(address asset, address stablecoin) public pure returns (bytes32) {
        return keccak256(abi.encode(asset, stablecoin));
    }

    function deployMarket(address asset, address stablecoin, address oracle, address registry)
        external
        returns (address market)
    {
        if (
            asset == address(0) || stablecoin == address(0) || oracle == address(0) || registry == address(0)
                || asset == stablecoin
        ) {
            revert InvalidMarket();
        }
        if (IMarketRegistry(registry).riskGovernance() != msg.sender) {
            revert NotRiskGovernance();
        }

        bytes32 salt = marketSalt(asset, stablecoin);
        if (marketOf[salt] != address(0)) revert MarketAlreadyDeployed();
        address riskGovernance = IMarketRegistry(registry).riskGovernance();
        bytes memory initData =
            abi.encodeCall(StonkLend.initialize, (asset, stablecoin, oracle, registry, riskGovernance));
        market = address(new ERC1967Proxy{salt: salt}(implementation, initData));
        marketOf[salt] = market;
        emit MarketDeployed(salt, market, asset, stablecoin, oracle, registry);
    }

    function predictMarketAddress(address asset, address stablecoin, address oracle, address registry)
        external
        view
        returns (address)
    {
        bytes32 salt = marketSalt(asset, stablecoin);
        address riskGovernance = IMarketRegistry(registry).riskGovernance();
        bytes memory initData =
            abi.encodeCall(StonkLend.initialize, (asset, stablecoin, oracle, registry, riskGovernance));
        bytes memory initCode = bytes.concat(type(ERC1967Proxy).creationCode, abi.encode(implementation, initData));
        return Create2.computeAddress(salt, keccak256(initCode), address(this));
    }
}
