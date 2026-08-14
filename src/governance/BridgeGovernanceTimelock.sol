// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";

/// @title BridgeGovernanceTimelock
/// @notice Delays protocol administration while preserving guardian cancellation authority.
contract BridgeGovernanceTimelock is AccessManaged {
    struct Operation {
        address target;
        uint256 value;
        bytes data;
        bytes32 predecessor;
        uint64 executableAt;
        bool executed;
        bool cancelled;
    }

    uint64 public minDelay;
    uint64 public gracePeriod;
    mapping(bytes32 id => Operation operation) private _operations;
    mapping(bytes32 id => bool completed) public completed;

    error ZeroAddress();
    error ZeroDuration();
    error OperationExists(bytes32 id);
    error InvalidOperation(bytes32 id);
    error OperationNotReady(bytes32 id, uint256 executableAt);
    error OperationExpired(bytes32 id, uint256 expiresAt);
    error MissingPredecessor(bytes32 predecessor);
    error OnlyTimelock();
    error TimestampOverflow(uint256 timestamp);

    event OperationScheduled(
        bytes32 indexed id,
        address indexed target,
        uint256 value,
        bytes32 predecessor,
        uint64 executableAt
    );
    event OperationCancelled(bytes32 indexed id);
    event OperationExecuted(bytes32 indexed id, address indexed target, uint256 value);
    event DelayUpdated(uint64 previousDelay, uint64 newDelay);
    event GracePeriodUpdated(uint64 previousGracePeriod, uint64 newGracePeriod);

    constructor(address authority_, uint64 minDelay_, uint64 gracePeriod_)
        AccessManaged(authority_)
    {
        if (minDelay_ == 0 || gracePeriod_ == 0) revert ZeroDuration();
        minDelay = minDelay_;
        gracePeriod = gracePeriod_;
    }

    receive() external payable { }

    function hashOperation(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 predecessor,
        bytes32 salt
    ) public pure returns (bytes32) {
        return keccak256(abi.encode(target, value, data, predecessor, salt));
    }

    function schedule(
        address target,
        uint256 value,
        bytes calldata data,
        bytes32 predecessor,
        bytes32 salt,
        uint64 delay
    ) external onlyRole(Roles.GOVERNOR) returns (bytes32 id) {
        if (target == address(0)) revert ZeroAddress();
        id = hashOperation(target, value, data, predecessor, salt);
        Operation storage existing = _operations[id];
        if (existing.executableAt != 0 && !existing.cancelled) revert OperationExists(id);

        uint64 effectiveDelay = delay < minDelay ? minDelay : delay;
        uint256 timestamp = block.timestamp + effectiveDelay;
        if (timestamp > type(uint64).max) revert TimestampOverflow(timestamp);
        _operations[id] = Operation({
            target: target,
            value: value,
            data: data,
            predecessor: predecessor,
            executableAt: uint64(timestamp),
            executed: false,
            cancelled: false
        });
        emit OperationScheduled(id, target, value, predecessor, uint64(timestamp));
    }

    function cancel(bytes32 id) external onlyRole(Roles.GUARDIAN) {
        Operation storage operation_ = _operations[id];
        if (operation_.executableAt == 0 || operation_.executed || operation_.cancelled) {
            revert InvalidOperation(id);
        }
        operation_.cancelled = true;
        emit OperationCancelled(id);
    }

    function execute(bytes32 id) external payable returns (bytes memory result) {
        Operation storage operation_ = _operations[id];
        _requireReady(id, operation_);
        if (operation_.predecessor != bytes32(0) && !completed[operation_.predecessor]) {
            revert MissingPredecessor(operation_.predecessor);
        }
        operation_.executed = true;
        completed[id] = true;
        (bool success, bytes memory returndata) =
            operation_.target.call{ value: operation_.value }(operation_.data);
        if (!success) {
            assembly ("memory-safe") {
                revert(add(returndata, 0x20), mload(returndata))
            }
        }
        emit OperationExecuted(id, operation_.target, operation_.value);
        return returndata;
    }

    function updateDelay(uint64 newDelay) external {
        if (msg.sender != address(this)) revert OnlyTimelock();
        if (newDelay == 0) revert ZeroDuration();
        uint64 previous = minDelay;
        minDelay = newDelay;
        emit DelayUpdated(previous, newDelay);
    }

    function updateGracePeriod(uint64 newGracePeriod) external {
        if (msg.sender != address(this)) revert OnlyTimelock();
        if (newGracePeriod == 0) revert ZeroDuration();
        uint64 previous = gracePeriod;
        gracePeriod = newGracePeriod;
        emit GracePeriodUpdated(previous, newGracePeriod);
    }

    function operation(bytes32 id) external view returns (Operation memory) {
        return _operations[id];
    }

    function isReady(bytes32 id) external view returns (bool) {
        Operation memory operation_ = _operations[id];
        if (operation_.executableAt == 0 || operation_.executed || operation_.cancelled) {
            return false;
        }
        return block.timestamp >= operation_.executableAt
            && block.timestamp <= uint256(operation_.executableAt) + gracePeriod;
    }

    function _requireReady(bytes32 id, Operation memory operation_) internal view {
        if (operation_.executableAt == 0 || operation_.executed || operation_.cancelled) {
            revert InvalidOperation(id);
        }
        if (block.timestamp < operation_.executableAt) {
            revert OperationNotReady(id, operation_.executableAt);
        }
        uint256 expiresAt = uint256(operation_.executableAt) + gracePeriod;
        if (block.timestamp > expiresAt) revert OperationExpired(id, expiresAt);
    }
}
