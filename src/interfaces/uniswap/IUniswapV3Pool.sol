// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IUniswapV3Factory {
    function getPool(address, address, uint24) external view returns (address);
}

interface IV3Pool {
    function token0() external view returns (address);

    function token1() external view returns (address);

    function tickSpacing() external view returns (int24);

    function liquidity() external view returns (uint128);

    function ticks(int24)
        external
        view
        returns (
            uint128 liquidity_gross,
            int128 liquidity_net,
            uint256 fee_growth_outside0_x128,
            uint256 fee_growth_outside1_x128,
            int56 tick_cumulative_outside,
            uint160 seconds_per_liquidity_outside_x128,
            uint32 seconds_outside,
            bool initialized
        );

    function feeGrowthGlobal0X128() external view returns (uint256);

    function feeGrowthGlobal1X128() external view returns (uint256);

    function swap(
        address recipient,
        bool zero_for_one,
        int256 amount_specified,
        uint160 sqrt_price_limit_x96,
        bytes calldata data
    ) external returns (int256 amount0, int256 amount1);
}

interface IUniswapV3Pool is IV3Pool {
    function slot0()
        external
        view
        returns (
            uint160 sqrt_price_x96,
            int24 tick,
            uint16 observation_index,
            uint16 observation_cardinality,
            uint16 observation_cardinality_next,
            uint8 fee_protocol,
            bool unlocked
        );
}
