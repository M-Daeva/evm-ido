// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal UUPS upgradeability (DISCUSSION.md D3), hand-rolled:
/// - the ERC-1967 implementation slot holds the implementation address (written by the
///   proxy constructor and by upgradeToAndCall);
/// - only the proxy may call upgradeToAndCall (guarded via __self);
/// - each contract overrides _authorizeUpgrade with onlyAdmin.
///
/// UPGRADE SAFETY: state layout of inheriting contracts must remain append-only across
/// upgrades (existing slots may not move or be reused). The layout per contract is
/// documented in its NatSpec header.
abstract contract UUPSUpgradeable {
    /// @dev keccak256("eip1967.proxy.implementation") - 1
    bytes32 internal constant IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    /// @dev The implementation contract's own address. Immutable is safe here: it is
    /// baked into the implementation bytecode and always differs from `address(this)`
    /// when called through the proxy.
    address private immutable __self = address(this);

    error NotProxy();
    error InvalidImplementation();

    event Upgraded(address indexed implementation);

    modifier onlyProxy() {
        require(address(this) != __self, NotProxy());
        _;
    }

    /// @notice Upgrade to `newImplementation` and delegatecall `data` to it.
    function upgradeToAndCall(address newImplementation, bytes calldata data)
        external
        payable
        onlyProxy
    {
        _authorizeUpgrade(newImplementation);
        _upgradeToAndCall(newImplementation, data);
    }

    function proxiableUUID() external view virtual returns (bytes32) {
        return IMPLEMENTATION_SLOT;
    }

    /// @dev Override with e.g. onlyAdmin.
    function _authorizeUpgrade(address newImplementation) internal virtual;

    function _upgradeToAndCall(address newImplementation, bytes memory data) internal {
        require(newImplementation.code.length > 0, InvalidImplementation());
        assembly {
            sstore(IMPLEMENTATION_SLOT, newImplementation)
        }
        emit Upgraded(newImplementation);
        if (data.length > 0) {
            (bool success, bytes memory returndata) = newImplementation.delegatecall(data);
            if (!success) {
                assembly {
                    returndatacopy(0, 0, mload(returndata))
                    revert(0, mload(returndata))
                }
            }
        }
    }
}
