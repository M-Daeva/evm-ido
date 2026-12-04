// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal initializer guard for UUPS implementation contracts.
/// Implementation contracts must not use constructors for init state: constructor storage
/// writes go to the implementation's own storage and are invisible through the proxy.
/// `initialize` runs via delegatecall from the proxy instead, guarded by this modifier.
abstract contract Initializable {
    uint8 private _initialized;
    bool private _initializing;

    error AlreadyInitialized();

    modifier initializer() {
        require(!_initializing && _initialized == 0, AlreadyInitialized());
        _initialized = 1;
        _initializing = true;
        _;
        _initializing = false;
    }
}
