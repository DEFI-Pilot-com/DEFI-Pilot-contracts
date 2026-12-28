// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal Aave V3 AddressesProvider surface: the price oracle and the pool data provider.
interface IAavePoolAddressesProvider {
    function getPriceOracle() external view returns (address);

    function getPoolDataProvider() external view returns (address);
}
