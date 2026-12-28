// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IV3Pool} from "../../uniswap/IUniswapV3Pool.sol";

interface IPancakeV3Pool is IV3Pool {
    /// @dev fee_protocol packs two shares of the swap fee, 10000 = 100%: token0 in the lower 16 bits, token1 in the
    ///      upper 16.
    function slot0()
        external
        view
        returns (
            uint160 sqrt_price_x96,
            int24 tick,
            uint16 observation_index,
            uint16 observation_cardinality,
            uint16 observation_cardinality_next,
            uint32 fee_protocol,
            bool unlocked
        );

    function lmPool() external view returns (address);
}
