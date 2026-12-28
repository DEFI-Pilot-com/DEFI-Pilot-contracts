// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IGenericSwapFacetV3 {
    struct SwapData {
        address callTo;
        address approveTo;
        address sendingAssetId;
        address receivingAssetId;
        uint256 fromAmount;
        bytes callData;
        bool requiresDeposit;
    }

    function swapTokensSingleV3ERC20ToERC20(
        bytes32 transaction_id,
        string calldata integrator,
        string calldata referrer,
        address receiver,
        uint256 min_amount_out,
        SwapData calldata swap_data
    ) external;

    function swapTokensMultipleV3ERC20ToERC20(
        bytes32 transaction_id,
        string calldata integrator,
        string calldata referrer,
        address receiver,
        uint256 min_amount_out,
        SwapData[] calldata swap_data
    ) external;
}
