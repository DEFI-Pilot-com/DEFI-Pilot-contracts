// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TokenOutput} from "./IPActionSwapPTV3.sol";

interface IPActionMiscV3 {
    function redeemPyToToken(
        address receiver,
        address yield_token,
        uint256 py_amount,
        TokenOutput calldata token_output
    ) external returns (uint256 tokens_received, uint256 intermediate_sy);
}
