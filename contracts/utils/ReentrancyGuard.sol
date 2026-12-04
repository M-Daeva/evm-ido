// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal reentrancy guard.
/// NOTE: deliberately does NOT initialize its slot in a constructor (constructor writes
/// never reach proxy storage); the `!= 2` check treats the zero-initialized proxy slot
/// as "not entered".
abstract contract ReentrancyGuard {
    uint256 private _reentrancyStatus;

    error ReentrantCall();

    modifier nonReentrant() {
        require(_reentrancyStatus != 2, ReentrantCall());
        _reentrancyStatus = 2;
        _;
        _reentrancyStatus = 1;
    }
}
