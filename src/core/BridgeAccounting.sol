// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";

/// @title BridgeAccounting
/// @notice Append-only bridge volume accounting with per-operation settlement state.
contract BridgeAccounting is AccessManaged {
    enum Direction {
        Inbound,
        Outbound
    }

    enum OperationStatus {
        None,
        Pending,
        Finalized,
        Cancelled
    }

    struct AssetTotals {
        uint256 grossAmount;
        uint256 netAmount;
        uint256 feeAmount;
        uint256 mintedAmount;
        uint256 burnedAmount;
        uint256 pendingAmount;
        uint256 finalizedAmount;
        uint256 cancelledAmount;
        uint64 operationCount;
        uint64 pendingOperations;
        uint64 finalizedOperations;
        uint64 cancelledOperations;
    }

    struct OperationRecord {
        bytes32 assetId;
        uint256 grossAmount;
        uint256 netAmount;
        uint256 feeAmount;
        uint256 mintedAmount;
        uint256 burnedAmount;
        uint64 recordedAt;
        uint64 completedAt;
        Direction direction;
        OperationStatus status;
    }

    error InvalidOperationId();
    error InvalidAssetId();
    error ZeroGrossAmount();
    error InvalidAmountBreakdown(uint256 grossAmount, uint256 netAmount, uint256 feeAmount);
    error InvalidMintedAmount(uint256 mintedAmount, uint256 grossAmount);
    error InvalidBurnedAmount(uint256 burnedAmount, uint256 grossAmount);
    error OperationAlreadyRecorded(bytes32 operationId);
    error OperationNotFound(bytes32 operationId);
    error OperationNotPending(bytes32 operationId, OperationStatus currentStatus);
    error TimestampOverflow(uint256 timestamp);
    error OperationCountOverflow();

    event OperationRecorded(
        bytes32 indexed operationId,
        bytes32 indexed assetId,
        Direction indexed direction,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount,
        uint256 mintedAmount,
        uint256 burnedAmount
    );
    event OperationFinalized(
        bytes32 indexed operationId, bytes32 indexed assetId, uint256 grossAmount
    );
    event OperationCancelled(
        bytes32 indexed operationId, bytes32 indexed assetId, uint256 grossAmount
    );

    mapping(bytes32 assetId => AssetTotals totals) private _assetTotals;
    mapping(bytes32 operationId => OperationRecord record) private _operations;
    AssetTotals private _globalTotals;

    constructor(address authority_) AccessManaged(authority_) { }

    function recordInbound(
        bytes32 operationId,
        bytes32 assetId,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount,
        uint256 mintedAmount
    ) external onlyRole(Roles.BRIDGE) {
        _record(
            operationId,
            assetId,
            Direction.Inbound,
            grossAmount,
            netAmount,
            feeAmount,
            mintedAmount,
            0
        );
    }

    function recordOutbound(
        bytes32 operationId,
        bytes32 assetId,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount,
        uint256 burnedAmount
    ) external onlyRole(Roles.BRIDGE) {
        _record(
            operationId,
            assetId,
            Direction.Outbound,
            grossAmount,
            netAmount,
            feeAmount,
            0,
            burnedAmount
        );
    }

    function finalizeOperation(bytes32 operationId) external onlyRole(Roles.BRIDGE) {
        OperationRecord storage record = _requirePendingOperation(operationId);
        record.status = OperationStatus.Finalized;
        record.completedAt = _safeTimestamp();

        _movePendingToFinalized(_assetTotals[record.assetId], record.grossAmount);
        _movePendingToFinalized(_globalTotals, record.grossAmount);
        emit OperationFinalized(operationId, record.assetId, record.grossAmount);
    }

    function cancelOperation(bytes32 operationId) external onlyRole(Roles.BRIDGE) {
        OperationRecord storage record = _requirePendingOperation(operationId);
        record.status = OperationStatus.Cancelled;
        record.completedAt = _safeTimestamp();

        _movePendingToCancelled(_assetTotals[record.assetId], record.grossAmount);
        _movePendingToCancelled(_globalTotals, record.grossAmount);
        emit OperationCancelled(operationId, record.assetId, record.grossAmount);
    }

    function getAssetTotals(bytes32 assetId) external view returns (AssetTotals memory) {
        return _assetTotals[assetId];
    }

    function getGlobalTotals() external view returns (AssetTotals memory) {
        return _globalTotals;
    }

    function getOperation(bytes32 operationId) external view returns (OperationRecord memory) {
        OperationRecord storage record = _operations[operationId];
        if (record.status == OperationStatus.None) revert OperationNotFound(operationId);
        return record;
    }

    function _record(
        bytes32 operationId,
        bytes32 assetId,
        Direction direction,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount,
        uint256 mintedAmount,
        uint256 burnedAmount
    ) internal {
        if (operationId == bytes32(0)) revert InvalidOperationId();
        if (assetId == bytes32(0)) revert InvalidAssetId();
        if (grossAmount == 0) revert ZeroGrossAmount();
        if (_operations[operationId].status != OperationStatus.None) {
            revert OperationAlreadyRecorded(operationId);
        }
        if (netAmount > grossAmount || feeAmount != grossAmount - netAmount) {
            revert InvalidAmountBreakdown(grossAmount, netAmount, feeAmount);
        }
        if (mintedAmount > grossAmount) revert InvalidMintedAmount(mintedAmount, grossAmount);
        if (burnedAmount > grossAmount) revert InvalidBurnedAmount(burnedAmount, grossAmount);

        _operations[operationId] = OperationRecord({
            assetId: assetId,
            grossAmount: grossAmount,
            netAmount: netAmount,
            feeAmount: feeAmount,
            mintedAmount: mintedAmount,
            burnedAmount: burnedAmount,
            recordedAt: _safeTimestamp(),
            completedAt: 0,
            direction: direction,
            status: OperationStatus.Pending
        });

        _applyRecord(
            _assetTotals[assetId], grossAmount, netAmount, feeAmount, mintedAmount, burnedAmount
        );
        _applyRecord(_globalTotals, grossAmount, netAmount, feeAmount, mintedAmount, burnedAmount);

        emit OperationRecorded(
            operationId,
            assetId,
            direction,
            grossAmount,
            netAmount,
            feeAmount,
            mintedAmount,
            burnedAmount
        );
    }

    function _applyRecord(
        AssetTotals storage totals,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount,
        uint256 mintedAmount,
        uint256 burnedAmount
    ) internal {
        totals.grossAmount += grossAmount;
        totals.netAmount += netAmount;
        totals.feeAmount += feeAmount;
        totals.mintedAmount += mintedAmount;
        totals.burnedAmount += burnedAmount;
        totals.pendingAmount += grossAmount;
        totals.operationCount = _increment(totals.operationCount);
        totals.pendingOperations = _increment(totals.pendingOperations);
    }

    function _movePendingToFinalized(AssetTotals storage totals, uint256 amount) internal {
        totals.pendingAmount -= amount;
        totals.finalizedAmount += amount;
        totals.pendingOperations -= 1;
        totals.finalizedOperations = _increment(totals.finalizedOperations);
    }

    function _movePendingToCancelled(AssetTotals storage totals, uint256 amount) internal {
        totals.pendingAmount -= amount;
        totals.cancelledAmount += amount;
        totals.pendingOperations -= 1;
        totals.cancelledOperations = _increment(totals.cancelledOperations);
    }

    function _requirePendingOperation(bytes32 operationId)
        internal
        view
        returns (OperationRecord storage record)
    {
        record = _operations[operationId];
        if (record.status == OperationStatus.None) revert OperationNotFound(operationId);
        if (record.status != OperationStatus.Pending) {
            revert OperationNotPending(operationId, record.status);
        }
    }

    function _increment(uint64 current) internal pure returns (uint64) {
        if (current == type(uint64).max) revert OperationCountOverflow();
        return current + 1;
    }

    function _safeTimestamp() internal view returns (uint64) {
        // forge-lint: disable-next-line(block-timestamp)
        if (block.timestamp > type(uint64).max) revert TimestampOverflow(block.timestamp);
        return uint64(block.timestamp);
    }
}
