// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IRewardVault {
    enum HarvestPolicy {
        CHECKPOINT,
        HARVEST
    }

    function asset() external view returns (address);
    function balanceOf(address account) external view returns (uint256);
    function convertToAssets(uint256 shares) external view returns (uint256);

    function gauge() external view returns (address);
    function POLICY() external view returns (HarvestPolicy);

    function getRewardTokens() external view returns (address[] memory);
    function earned(address account, address token) external view returns (uint128);
}
