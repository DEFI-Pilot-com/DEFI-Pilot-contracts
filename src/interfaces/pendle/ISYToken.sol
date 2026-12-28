// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface ISYToken {
    enum AssetType {
        TOKEN,
        LIQUIDITY
    }

    function assetInfo() external view returns (AssetType asset_type, address asset_address, uint8 asset_decimals);

    function yieldToken() external view returns (address yield_token);

    function previewDeposit(address input_token, uint256 token_amount)
        external
        view
        returns (uint256 shares_received);

    function previewRedeem(address output_token, uint256 share_amount)
        external
        view
        returns (uint256 tokens_received);
}
