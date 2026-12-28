// SPDX-License-Identifier: MIT
// Copyright (c) 2023-2026 Morpho Association
// Reduced from https://github.com/morpho-org/morpho-blue (license: LICENSE-MIT)
pragma solidity 0.8.30;

import {MarketParams, Market} from "./IMorphoMarket.sol";

interface IIrm {
    function borrowRateView(MarketParams calldata marketParams, Market calldata market)
        external
        view
        returns (uint256);
}
