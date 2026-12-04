// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice The subset of the Minter used by the Vesting contract.
interface IMinter {
    /// @notice Mint `amount` of a minter-created token to `recipient`.
    /// Only callable in Minter mode by whitelisted minters (the vesting contract).
    function mint(address token, uint256 amount, address recipient) external;

    /// @notice The creator/owner of `token` recorded by the minter (0 if unknown).
    function tokenOwner(address token) external view returns (address);
}
