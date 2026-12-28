// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IV3ForkQuoter {
    struct QuoteExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint24 fee;
        uint160 sqrtPriceLimitX96;
    }

    function quoteExactInputSingle(QuoteExactInputSingleParams calldata params)
        external
        returns (
            uint256 amount_out,
            uint160 sqrt_price_x96_after,
            uint32 initialized_ticks_crossed,
            uint256 gas_estimate
        );

    function quoteExactInput(bytes calldata path, uint256 amount_in)
        external
        returns (
            uint256 amount_out,
            uint160[] memory sqrt_price_x96_after_list,
            uint32[] memory initialized_ticks_crossed_list,
            uint256 gas_estimate
        );
}
