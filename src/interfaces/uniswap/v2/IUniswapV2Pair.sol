// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IUniswapV2Pair {
    function token0() external view returns (address);

    function token1() external view returns (address);

    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 block_timestamp_last);

    function totalSupply() external view returns (uint256);

    function balanceOf(address) external view returns (uint256);

    function mint(address to) external returns (uint256);

    function burn(address to) external returns (uint256 amount0, uint256 amount1);

    function swap(uint256 amount0_out, uint256 amount1_out, address to, bytes calldata data) external;
}
