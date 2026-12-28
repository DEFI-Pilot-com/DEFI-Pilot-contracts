// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @notice Parameters of `ExchangeRouter.createDeposit` in GMX V2.
/// @dev They hold no account and no deposit amounts: GMX takes the account from the caller and the amounts from the
///      tokens sent to its deposit vault.
interface DepositUtils {
    struct CreateDepositParamsAddresses {
        address receiver;
        address callbackContract;
        address uiFeeReceiver;
        address market;
        address initialLongToken;
        address initialShortToken;
        address[] longTokenSwapPath;
        address[] shortTokenSwapPath;
    }

    struct CreateDepositParams {
        CreateDepositParamsAddresses addresses;
        uint256 minMarketTokens;
        bool shouldUnwrapNativeToken;
        uint256 executionFee;
        uint256 callbackGasLimit;
        bytes32[] dataList;
    }
}
