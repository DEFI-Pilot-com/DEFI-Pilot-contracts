// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {INonfungiblePositionManager} from "../../interfaces/pancake/interfaces/INonfungiblePositionManager.sol";
import {IPancakeV3Pool} from "../../interfaces/pancake/v3-core/IPancakeV3Pool.sol";
import {V3Position, V3PositionValue} from "./V3PositionValue.sol";

library PancakeV3PositionValue {
    function fees(INonfungiblePositionManager manager, V3Position memory position)
        internal
        view
        returns (uint256 amount0, uint256 amount1)
    {
        IPancakeV3Pool pool = IPancakeV3Pool(V3PositionValue.getPool(manager, position));
        (, int24 tick,,,,,) = pool.slot0();
        return V3PositionValue.fees(position, pool, tick);
    }

    /// @notice Uncollected fees of the position in both tokens.
    function fees(INonfungiblePositionManager manager, uint256 token_id)
        internal
        view
        returns (uint256 amount0, uint256 amount1)
    {
        return fees(manager, V3PositionValue.read(manager, token_id));
    }

    /// @notice Token amounts of the position's liquidity at the given price, without fees.
    function principal(INonfungiblePositionManager manager, uint256 token_id, uint160 sqrt_price_x96)
        internal
        view
        returns (uint256 amount0, uint256 amount1)
    {
        return V3PositionValue.principal(V3PositionValue.read(manager, token_id), sqrt_price_x96);
    }
}
