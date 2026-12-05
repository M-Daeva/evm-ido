// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Minimal CREATE2 deployer (D13): deploys the three UUPS proxies at
/// deterministic addresses on every chain. Deploy each with a fixed salt;
/// computeAddress precomputes the proxy address from the init code hash — this is what
/// removes the deployment-order chicken-and-egg (e.g. the vesting needs the presale
/// address: both proxy addresses are precomputable before anything is deployed).
contract Create2Deployer {
    event Deployed(address indexed addr, bytes32 indexed salt);

    error DeployFailed();

    /// @dev initCode = abi.encodePacked(type(ERC1967Proxy).creationCode,
    ///      abi.encode(implementation, initData))
    function deploy(bytes32 salt, bytes calldata initCode) external payable returns (address addr) {
        assembly {
            addr := create2(callvalue(), add(initCode.offset, 0x20), initCode.length, salt)
        }
        require(addr != address(0), DeployFailed());
        emit Deployed(addr, salt);
    }

    function computeAddress(bytes32 salt, bytes32 initCodeHash) external view returns (address) {
        return address(
            uint160(
                uint256(keccak256(abi.encodePacked(hex"ff", address(this), salt, initCodeHash)))
            )
        );
    }
}
