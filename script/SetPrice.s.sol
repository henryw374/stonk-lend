// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";

interface IPriceFeedCatalog {
    function getCatalog()
        external
        view
        returns (
            address[] memory assets,
            string[] memory symbols,
            string[] memory names,
            address[] memory oracles,
            address[] memory markets,
            uint8[] memory statuses
        );
}

interface IMutablePriceFeed {
    function setPrice(int256 newPrice) external;
}

/// @notice Set a cataloged local mock B20 price in whole USD.
/// Run through scripts/set-local-price.sh, for example:
///   scripts/set-local-price.sh AAPL 175
contract SetPrice is Script {
    uint256 private constant ORACLE_DECIMALS = 1e8;

    function run(string memory requestedSymbol, uint256 priceUsd) external {
        require(priceUsd > 0, "price must be positive");
        address registry = vm.envAddress("REGISTRY");
        (, string[] memory symbols, string[] memory names, address[] memory oracles,,) =
            IPriceFeedCatalog(registry).getCatalog();

        for (uint256 i; i < symbols.length; ++i) {
            if (_matchesSymbol(symbols[i], requestedSymbol)) {
                vm.startBroadcast();
                IMutablePriceFeed(oracles[i]).setPrice(int256(priceUsd * ORACLE_DECIMALS));
                vm.stopBroadcast();
                console.log("Updated", symbols[i], names[i]);
                console.log("New USD price:", priceUsd);
                console.log("Oracle:", oracles[i]);
                return;
            }
        }
        revert("symbol not found in registry catalog");
    }

    function _matchesSymbol(string memory catalogSymbol, string memory requestedSymbol)
        private
        pure
        returns (bool)
    {
        bytes memory catalog = bytes(catalogSymbol);
        bytes memory requested = bytes(requestedSymbol);
        uint256 catalogLength = catalog.length;
        if (catalogLength == requested.length + 1 && _lower(catalog[catalogLength - 1]) == bytes1("c")) {
            catalogLength -= 1;
        }
        if (catalogLength != requested.length) return false;
        for (uint256 i; i < catalogLength; ++i) {
            if (_lower(catalog[i]) != _lower(requested[i])) return false;
        }
        return true;
    }

    function _lower(bytes1 value) private pure returns (bytes1) {
        return value >= bytes1("A") && value <= bytes1("Z") ? bytes1(uint8(value) + 32) : value;
    }
}
