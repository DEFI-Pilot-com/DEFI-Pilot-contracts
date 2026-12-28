// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Parameters of `ExchangeRouter.createWithdrawal` in GMX V2.
/// @dev They hold no account and no GM amount: GMX takes the account from the caller and the amount from the GM
///      tokens sent to its withdrawal vault.
interface WithdrawalUtils {
    struct CreateWithdrawalParamsAddresses {
        address receiver;
        address callbackContract;
        address uiFeeReceiver;
        address market;
        address[] longTokenSwapPath;
        address[] shortTokenSwapPath;
    }

    struct CreateWithdrawalParams {
        CreateWithdrawalParamsAddresses addresses;
        uint256 minLongTokenAmount;
        uint256 minShortTokenAmount;
        bool shouldUnwrapNativeToken;
        uint256 executionFee;
        uint256 callbackGasLimit;
        bytes32[] dataList;
    }
}
