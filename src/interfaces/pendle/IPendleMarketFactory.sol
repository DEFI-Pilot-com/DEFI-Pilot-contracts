// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IPendleMarketFactory {
    function isValidMarket(address market) external view returns (bool valid);
}
