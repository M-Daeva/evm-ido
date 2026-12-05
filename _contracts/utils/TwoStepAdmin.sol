// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice 2-step admin rotation shared by all three contracts (DISCUSSION.md D12):
/// the admin proposes a new admin, the new admin confirms within ROTATION_PERIOD.
/// The rotation state is packed: admin + expiration share one slot, pendingAdmin one more.
abstract contract TwoStepAdmin {
    /// @dev Hardcoded proposal validity (D12).
    uint64 public constant ROTATION_PERIOD = 7 days;

    struct RotationState {
        address admin;
        uint64 rotationExpirationDate;
        address pendingAdmin;
    }

    RotationState public rotationState;

    error NotAdmin();
    error NotPendingAdmin();
    error RotationExpired();
    error ZeroAddress();

    modifier onlyAdmin() {
        require(msg.sender == rotationState.admin, NotAdmin());
        _;
    }

    /// @notice Propose a new admin (step 1). Rust: the `admin` option of `update_config`.
    function transferAdminOwnership(address newAdmin) external onlyAdmin {
        require(newAdmin != address(0), ZeroAddress());
        rotationState.pendingAdmin = newAdmin;
        rotationState.rotationExpirationDate = uint64(block.timestamp) + ROTATION_PERIOD;
        _configChanged();
    }

    /// @notice Accept the pending admin role (step 2). Rust: `try_confirm_admin_rotation`.
    function acceptAdminOwnership() external {
        require(msg.sender == rotationState.pendingAdmin, NotPendingAdmin());
        require(block.timestamp <= rotationState.rotationExpirationDate, RotationExpired());
        rotationState.admin = rotationState.pendingAdmin;
        delete rotationState.pendingAdmin;
        rotationState.rotationExpirationDate = 0;
        _configChanged();
    }

    /// @dev Hook so each contract emits its ConfigUpdated event on rotation changes (D21).
    function _configChanged() internal virtual;
}
