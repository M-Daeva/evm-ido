// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal Uniswap V3 pool interface. The pool address uniquely identifies
/// (token0, token1, fee) — the fee tier is immutable on the pool and is read at claim
/// time, so the vesting config stores only the pool address (DISCUSSION.md D20, §10.3).
interface IUniswapV3Pool {
    function token0() external view returns (address);
    function token1() external view returns (address);
    function fee() external view returns (uint24);
}
