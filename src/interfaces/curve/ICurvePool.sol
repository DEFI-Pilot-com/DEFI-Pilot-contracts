// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

interface ICurvePool {
    function coins(uint256 i) external view returns (address);
    function balances(uint256 i) external view returns (uint256);
    function get_virtual_price() external view returns (uint256);
    function gamma() external view returns (uint256);
    function price_scale() external view returns (uint256);
    function price_scale(uint256 i) external view returns (uint256);
}
