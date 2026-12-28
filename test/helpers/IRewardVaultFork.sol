// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IRewardVault} from "../../src/interfaces/stakeDAO/IRewardVault.sol";

interface IRewardVaultFork is IRewardVault {
    function getRewardsDistributor(address token) external view returns (address);
    function depositRewards(address token, uint128 amount) external;
}
