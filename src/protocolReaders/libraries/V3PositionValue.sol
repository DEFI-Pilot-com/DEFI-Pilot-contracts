// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {FixedPoint128} from "@uniswap/v4-core/src/libraries/FixedPoint128.sol";
import {INonfungiblePositionManager} from "../../interfaces/uniswap/INonfungiblePositionManager.sol";
import {IUniswapV3Factory, IV3Pool} from "../../interfaces/uniswap/IUniswapV3Pool.sol";
import {LiquidityAmounts} from "./LiquidityAmounts.sol";
import {TickMath} from "./TickMath.sol";

struct V3Position {
    address token0;
    address token1;
    uint24 fee;
    int24 tick_lower;
    int24 tick_upper;
    uint128 liquidity;
    uint256 fee_growth_inside0_last_x128;
    uint256 fee_growth_inside1_last_x128;
    uint128 owed0;
    uint128 owed1;
}

/// @notice Values Uniswap V3 and PancakeSwap V3 positions: principal at a given price and uncollected fees.
library V3PositionValue {
    function read(INonfungiblePositionManager manager, uint256 token_id)
        internal
        view
        returns (V3Position memory position)
    {
        (
            ,
            ,
            position.token0,
            position.token1,
            position.fee,
            position.tick_lower,
            position.tick_upper,
            position.liquidity,
            position.fee_growth_inside0_last_x128,
            position.fee_growth_inside1_last_x128,
            position.owed0,
            position.owed1
        ) = manager.positions(token_id);
    }

    /// @notice Pool of the position, taken from the manager's factory; reverts if there is none.
    function getPool(INonfungiblePositionManager manager, V3Position memory position)
        internal
        view
        returns (address pool)
    {
        require(position.token0 < position.token1);
        pool = IUniswapV3Factory(manager.factory()).getPool(position.token0, position.token1, position.fee);
        require(pool != address(0));
    }

    /// @notice Token amounts of the position's liquidity at the given price, rounded down.
    function principal(V3Position memory position, uint160 sqrt_price_x96)
        internal
        pure
        returns (uint256 amount0, uint256 amount1)
    {
        return LiquidityAmounts.getAmountsForLiquidity(
            sqrt_price_x96,
            TickMath.getSqrtRatioAtTick(position.tick_lower),
            TickMath.getSqrtRatioAtTick(position.tick_upper),
            position.liquidity
        );
    }

    /// @notice Uncollected fees: the amounts already owed plus those accrued since the position's last update.
    /// @dev Fee growth differences are computed unchecked: the pool counters are expected to wrap.
    function fees(V3Position memory position, IV3Pool pool, int24 tick)
        internal
        view
        returns (uint256 amount0, uint256 amount1)
    {
        (,, uint256 lower0, uint256 lower1,,,,) = pool.ticks(position.tick_lower);
        (,, uint256 upper0, uint256 upper1,,,,) = pool.ticks(position.tick_upper);
        uint256 growth0;
        uint256 growth1;
        unchecked {
            if (tick < position.tick_lower) {
                growth0 = lower0 - upper0;
                growth1 = lower1 - upper1;
            } else if (tick >= position.tick_upper) {
                growth0 = upper0 - lower0;
                growth1 = upper1 - lower1;
            } else {
                growth0 = pool.feeGrowthGlobal0X128() - lower0 - upper0;
                growth1 = pool.feeGrowthGlobal1X128() - lower1 - upper1;
            }
            growth0 -= position.fee_growth_inside0_last_x128;
            growth1 -= position.fee_growth_inside1_last_x128;
        }
        amount0 = position.owed0 + Math.mulDiv(growth0, position.liquidity, FixedPoint128.Q128);
        amount1 = position.owed1 + Math.mulDiv(growth1, position.liquidity, FixedPoint128.Q128);
    }
}
