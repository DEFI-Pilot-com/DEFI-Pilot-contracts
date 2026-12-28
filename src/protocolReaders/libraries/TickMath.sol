// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {TickMath as V4TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";

library TickMath {
    function getSqrtRatioAtTick(int24 tick) internal pure returns (uint160) {
        require(tick >= V4TickMath.MIN_TICK && tick <= V4TickMath.MAX_TICK, "T");
        return V4TickMath.getSqrtPriceAtTick(tick);
    }
}
