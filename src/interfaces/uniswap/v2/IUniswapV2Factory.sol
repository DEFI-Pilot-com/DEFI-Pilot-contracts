// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

interface IUniswapV2Factory {
    function getPair(address, address) external view returns (address);
}
