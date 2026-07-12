// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title SafeTransferLib
/// @notice ERC-20 and native-token transfers that tolerate optional return data.
/// @dev A successful ERC-20 operation must either return no data or encode true.
library SafeTransferLib {
    error SafeTransferFailed(address token, bytes4 selector);
    error SafeTransferETHFailed(address recipient, uint256 amount);
    error SafeTransferMalformedReturn(address token, bytes4 selector);

    bytes4 private constant TRANSFER_SELECTOR = 0xa9059cbb;
    bytes4 private constant TRANSFER_FROM_SELECTOR = 0x23b872dd;
    bytes4 private constant APPROVE_SELECTOR = 0x095ea7b3;
    bytes4 private constant BALANCE_OF_SELECTOR = 0x70a08231;
    bytes4 private constant ALLOWANCE_SELECTOR = 0xdd62ed3e;

    /// @notice Transfers `amount` tokens from this contract to `recipient`.
    function safeTransfer(address token, address recipient, uint256 amount) internal {
        bytes memory callData = abi.encodeWithSelector(TRANSFER_SELECTOR, recipient, amount);
        if (!_callOptionalReturn(token, callData)) {
            revert SafeTransferFailed(token, TRANSFER_SELECTOR);
        }
    }

    /// @notice Transfers `amount` tokens from `owner` to `recipient`.
    function safeTransferFrom(address token, address owner, address recipient, uint256 amount)
        internal
    {
        bytes memory callData =
            abi.encodeWithSelector(TRANSFER_FROM_SELECTOR, owner, recipient, amount);
        if (!_callOptionalReturn(token, callData)) {
            revert SafeTransferFailed(token, TRANSFER_FROM_SELECTOR);
        }
    }

    /// @notice Sets `spender`'s allowance, reverting on non-standard failure.
    function safeApprove(address token, address spender, uint256 amount) internal {
        bytes memory callData = abi.encodeWithSelector(APPROVE_SELECTOR, spender, amount);
        if (!_callOptionalReturn(token, callData)) {
            revert SafeTransferFailed(token, APPROVE_SELECTOR);
        }
    }

    /// @notice Sets allowance for tokens that require clearing it before update.
    function forceApprove(address token, address spender, uint256 amount) internal {
        bytes memory callData = abi.encodeWithSelector(APPROVE_SELECTOR, spender, amount);
        if (_callOptionalReturn(token, callData)) return;

        bytes memory clearData = abi.encodeWithSelector(APPROVE_SELECTOR, spender, 0);
        if (!_callOptionalReturn(token, clearData) || !_callOptionalReturn(token, callData)) {
            revert SafeTransferFailed(token, APPROVE_SELECTOR);
        }
    }

    /// @notice Increases an allowance without relying on token-side helpers.
    function safeIncreaseAllowance(address token, address spender, uint256 increase) internal {
        uint256 currentAllowance = safeAllowance(token, address(this), spender);
        forceApprove(token, spender, currentAllowance + increase);
    }

    /// @notice Decreases an allowance without relying on token-side helpers.
    function safeDecreaseAllowance(address token, address spender, uint256 decrease) internal {
        uint256 currentAllowance = safeAllowance(token, address(this), spender);
        if (decrease > currentAllowance) revert SafeTransferFailed(token, APPROVE_SELECTOR);
        unchecked {
            forceApprove(token, spender, currentAllowance - decrease);
        }
    }

    /// @notice Reads an ERC-20 balance and validates its ABI response.
    function safeBalanceOf(address token, address account) internal view returns (uint256 balance) {
        bytes memory callData = abi.encodeWithSelector(BALANCE_OF_SELECTOR, account);
        (bool success, bytes memory returnData) = token.staticcall(callData);
        if (!success || token.code.length == 0) {
            revert SafeTransferFailed(token, BALANCE_OF_SELECTOR);
        }
        if (returnData.length < 32) revert SafeTransferMalformedReturn(token, BALANCE_OF_SELECTOR);
        balance = abi.decode(returnData, (uint256));
    }

    /// @notice Reads an ERC-20 allowance and validates its ABI response.
    function safeAllowance(address token, address owner, address spender)
        internal
        view
        returns (uint256 allowance_)
    {
        bytes memory callData = abi.encodeWithSelector(ALLOWANCE_SELECTOR, owner, spender);
        (bool success, bytes memory returnData) = token.staticcall(callData);
        if (!success || token.code.length == 0) {
            revert SafeTransferFailed(token, ALLOWANCE_SELECTOR);
        }
        if (returnData.length < 32) revert SafeTransferMalformedReturn(token, ALLOWANCE_SELECTOR);
        allowance_ = abi.decode(returnData, (uint256));
    }

    /// @notice Transfers native currency while forwarding available gas.
    function safeTransferETH(address recipient, uint256 amount) internal {
        (bool success,) = recipient.call{ value: amount }("");
        if (!success) revert SafeTransferETHFailed(recipient, amount);
    }

    function _callOptionalReturn(address token, bytes memory callData)
        private
        returns (bool success)
    {
        if (token.code.length == 0) return false;

        bytes memory returnData;
        (success, returnData) = token.call(callData);
        if (!success) return false;
        if (returnData.length == 0) return true;
        if (returnData.length < 32) return false;

        uint256 returnedValue;
        assembly ("memory-safe") {
            returnedValue := mload(add(returnData, 0x20))
        }
        return returnedValue == 1;
    }
}
