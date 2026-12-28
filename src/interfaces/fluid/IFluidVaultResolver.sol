// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IFluidLiquidityResolver, VaultEntireData} from "./IFluidLiquidityResolver.sol";

interface IFluidVaultResolver is IFluidLiquidityResolver {
    function FACTORY() external view returns (address);

    function vaultByNftId(uint256 nftId) external view returns (address);

    function getAllVaultsAddresses() external view returns (address[] memory);

    function getVaultEntireData(address vault_) external view returns (VaultEntireData memory vaultData_);
}
