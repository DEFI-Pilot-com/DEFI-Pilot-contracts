// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {SqrtPriceMath} from "@uniswap/v4-core/src/libraries/SqrtPriceMath.sol";

library LiquidityAmounts {
    /// @notice Token amounts of the liquidity at the given price, rounded down; the range bounds may come in any order.
    function getAmountsForLiquidity(
        uint160 sqrt_price_x96,
        uint160 sqrt_price_a_x96,
        uint160 sqrt_price_b_x96,
        uint128 liquidity
    ) internal pure returns (uint256 amount0, uint256 amount1) {
        if (sqrt_price_a_x96 > sqrt_price_b_x96) {
            (sqrt_price_a_x96, sqrt_price_b_x96) = (sqrt_price_b_x96, sqrt_price_a_x96);
        }
        if (sqrt_price_x96 <= sqrt_price_a_x96) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrt_price_a_x96, sqrt_price_b_x96, liquidity, false);
        } else if (sqrt_price_x96 < sqrt_price_b_x96) {
            amount0 = SqrtPriceMath.getAmount0Delta(sqrt_price_x96, sqrt_price_b_x96, liquidity, false);
            amount1 = SqrtPriceMath.getAmount1Delta(sqrt_price_a_x96, sqrt_price_x96, liquidity, false);
        } else {
            amount1 = SqrtPriceMath.getAmount1Delta(sqrt_price_a_x96, sqrt_price_b_x96, liquidity, false);
        }
    }
}
