// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "../interfaces/IERC20.sol";

/// @notice Minimal safe-transfer helpers. USDT returns no value from approve/transfer/
/// transferFrom, so low-level calls are used and empty returndata is accepted.
library SafeERC20 {
    error TransferFailed();
    error TransferFromFailed();
    error ApproveFailed();
    error DecimalsReadFailed();

    function safeTransfer(IERC20 token, address to, uint256 amount) internal {
        (bool success, bytes memory returndata) =
            address(token).call(abi.encodeCall(IERC20.transfer, (to, amount)));
        _check(success, returndata, TransferFailed.selector);
    }

    function safeTransferFrom(IERC20 token, address from, address to, uint256 amount)
        internal
    {
        (bool success, bytes memory returndata) =
            address(token).call(abi.encodeCall(IERC20.transferFrom, (from, to, amount)));
        _check(success, returndata, TransferFromFailed.selector);
    }

    function safeApprove(IERC20 token, address spender, uint256 amount) internal {
        (bool success, bytes memory returndata) =
            address(token).call(abi.encodeCall(IERC20.approve, (spender, amount)));
        _check(success, returndata, ApproveFailed.selector);
    }

    /// @dev decimals() via staticcall — reverts if the token has no decimals() (the
    /// whitelist is admin-curated 6-decimal stablecoins, so this only catches mistakes).
    function safeDecimals(IERC20 token) internal view returns (uint8) {
        (bool success, bytes memory returndata) =
            address(token).staticcall(abi.encodeCall(IERC20.decimals, ()));
        require(success && returndata.length >= 32, DecimalsReadFailed());
        return abi.decode(returndata, (uint8));
    }

    function _check(bool success, bytes memory returndata, bytes4 errorSelector)
        private
        pure
    {
        if (!success) {
            // bubble the revert reason of the token call
            assembly {
                returndatacopy(0, 0, mload(returndata))
                revert(0, mload(returndata))
            }
        }
        if (returndata.length > 0 && !abi.decode(returndata, (bool))) {
            // revert with the custom error selector
            assembly {
                mstore(0, errorSelector)
                revert(0x1c, 4)
            }
        }
    }
}
