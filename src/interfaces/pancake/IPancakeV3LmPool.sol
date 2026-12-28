// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IPancakeV3LmPool {
    function getRewardGrowthInside(int24 tick_lower, int24 tick_upper) external view returns (uint256);

    function lastRewardTimestamp() external view returns (uint32);

    function lmLiquidity() external view returns (uint128);
}
