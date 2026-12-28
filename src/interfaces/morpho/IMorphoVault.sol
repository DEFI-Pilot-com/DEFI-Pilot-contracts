// SPDX-License-Identifier: MIT
// Copyright (c) 2025-2026 Morpho Association
// Reduced from https://github.com/morpho-org/vault-v2 (license: LICENSE-MIT)
pragma solidity 0.8.30;

interface IMorphoVault {
    function asset() external view returns (address);

    function balanceOf(address account) external view returns (uint256);

    function convertToAssets(uint256 shares) external view returns (uint256);

    function deposit(uint256 assets, address receiver) external returns (uint256);

    function withdraw(uint256 assets, address receiver, address owner) external returns (uint256);

    function redeem(uint256 shares, address receiver, address owner) external returns (uint256);

    function adapterRegistry() external view returns (address);

    function adaptersLength() external view returns (uint256);

    function adapters(uint256 index) external view returns (address);

    function liquidityAdapter() external view returns (address);

    function abdicated(bytes4 selector) external view returns (bool);
}
