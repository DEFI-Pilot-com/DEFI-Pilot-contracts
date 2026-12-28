// SPDX-License-Identifier: MIT
// Copyright (c) 2025-2026 Morpho Association
// Reduced from https://github.com/morpho-org/vault-v2 (license: LICENSE-MIT)
pragma solidity 0.8.30;

/// @notice Minimal view of the adapter registry a Vault V2 is pinned to.
interface IMorphoAdapterRegistry {
    function isInRegistry(address account) external view returns (bool);
}
