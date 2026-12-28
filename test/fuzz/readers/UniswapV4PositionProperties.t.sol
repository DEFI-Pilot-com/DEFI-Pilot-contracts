// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Extsload} from "@uniswap/v4-core/src/Extsload.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {UniswapV4PoolLibrary} from "../../../src/protocolReaders/uniswapV4PoolLibrary.sol";

contract UniswapV4PositionProperties is Test, Extsload {
    function testFuzz_PositionKeyAndAmountsMatchOriginalLibraries(
        address owner,
        bytes32 salt,
        int24 tickLower,
        int24 tickUpper,
        uint160 price,
        uint128 liquidity,
        bool reverse
    ) external {
        tickLower = int24(bound(int256(tickLower), TickMath.MIN_TICK, TickMath.MAX_TICK - 1));
        tickUpper = int24(bound(int256(tickUpper), tickLower + 1, TickMath.MAX_TICK));
        uint160 lower = TickMath.getSqrtPriceAtTick(tickLower);
        uint160 upper = TickMath.getSqrtPriceAtTick(tickUpper);
        uint160 inside = uint160(bound(uint256(price), lower + 1, upper - 1));
        uint160[5] memory prices = [lower - 1, lower, inside, upper, upper + 1];
        if (reverse) (tickLower, tickUpper) = (tickUpper, tickLower);

        PoolId poolId = PoolId.wrap(bytes32(uint256(1)));
        bytes32 key = Position.calculatePositionKey(owner, tickLower, tickUpper, salt);
        bytes32 slot = StateLibrary._getPositionInfoSlot(poolId, key);
        vm.store(address(this), slot, bytes32(uint256(liquidity)));
        vm.expectCall(
            address(this), abi.encodeWithSignature("extsload(bytes32,uint256)", slot, 3), uint64(prices.length)
        );

        for (uint256 i; i < prices.length; ++i) {
            uint160 clamped = prices[i] < lower ? lower : prices[i] > upper ? upper : prices[i];
            uint256 expected0 = Math.mulDiv(uint256(liquidity) << 96, upper - clamped, upper) / clamped;
            uint256 expected1 = Math.mulDiv(liquidity, clamped - lower, 1 << 96);
            (uint256 amount0, uint256 amount1) = UniswapV4PoolLibrary._getUniswapV4AmountsInPool(
                IPoolManager(address(this)), poolId, tickLower, tickUpper, salt, owner, prices[i]
            );
            assertEq(amount0, expected0);
            assertEq(amount1, expected1);
        }
    }
}
