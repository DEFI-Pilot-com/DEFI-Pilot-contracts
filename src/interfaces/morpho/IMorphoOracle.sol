// SPDX-License-Identifier: MIT
// Copyright (c) 2023-2026 Morpho Association
// Reduced from https://github.com/morpho-org/morpho-blue (license: LICENSE-MIT)
pragma solidity 0.8.30;

interface IMorphoOracle {
    function price() external view returns (uint256);
}
