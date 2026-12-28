// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IPMarket {
    function readTokens() external view returns (address sy, address pt, address yt);

    function factory() external view returns (address market_factory);

    function isExpired() external view returns (bool expired);

    function expiry() external view returns (uint256 expiry_timestamp);
}
