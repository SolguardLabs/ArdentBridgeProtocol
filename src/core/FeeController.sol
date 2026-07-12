// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";

/// @title FeeController
/// @notice Stores asset fee schedules and produces deterministic fee quotations.
contract FeeController is AccessManaged {
    struct FeeSchedule {
        uint16 inboundFeeBps;
        uint16 outboundFeeBps;
        uint128 minimumFee;
        uint128 maximumFee;
        uint64 revision;
        bool enabled;
        bool configured;
    }

    error InvalidTreasury();
    error InvalidAssetId();
    error InvalidFeeBps(uint16 suppliedBps);
    error InvalidFeeBounds(uint128 minimumFee, uint128 maximumFee);
    error FeeScheduleNotConfigured(bytes32 assetId);
    error FeeScheduleDisabled(bytes32 assetId);
    error FeeExceedsTransfer(bytes32 assetId, uint256 fee, uint256 amount);
    error RevisionOverflow(bytes32 assetId);

    event TreasuryUpdated(address indexed previousTreasury, address indexed newTreasury);
    event FeeScheduleUpdated(
        bytes32 indexed assetId,
        uint16 inboundFeeBps,
        uint16 outboundFeeBps,
        uint128 minimumFee,
        uint128 maximumFee,
        uint64 revision
    );
    event FeeScheduleStatusChanged(bytes32 indexed assetId, bool enabled, uint64 revision);

    uint256 public constant BPS_DENOMINATOR = 10_000;
    uint16 public constant MAX_FEE_BPS = 10_000;

    address public treasury;
    mapping(bytes32 assetId => FeeSchedule schedule) private _schedules;

    constructor(address authority_, address initialTreasury) AccessManaged(authority_) {
        if (initialTreasury == address(0)) revert InvalidTreasury();
        treasury = initialTreasury;
        emit TreasuryUpdated(address(0), initialTreasury);
    }

    function setTreasury(address newTreasury) external onlyRole(Roles.TREASURY) {
        if (newTreasury == address(0)) revert InvalidTreasury();
        address previousTreasury = treasury;
        treasury = newTreasury;
        emit TreasuryUpdated(previousTreasury, newTreasury);
    }

    /// @notice Creates or replaces the fee schedule for an asset.
    /// @dev A maximum fee of zero means that no maximum clamp is applied.
    function setFeeSchedule(
        bytes32 assetId,
        uint16 inboundFeeBps,
        uint16 outboundFeeBps,
        uint128 minimumFee,
        uint128 maximumFee
    ) external onlyRole(Roles.ASSET_ADMIN) {
        if (assetId == bytes32(0)) revert InvalidAssetId();
        _validateSchedule(inboundFeeBps, outboundFeeBps, minimumFee, maximumFee);

        FeeSchedule storage schedule = _schedules[assetId];
        uint64 revision = schedule.configured ? _nextRevision(assetId, schedule.revision) : 1;
        bool enabled = schedule.configured ? schedule.enabled : true;

        schedule.inboundFeeBps = inboundFeeBps;
        schedule.outboundFeeBps = outboundFeeBps;
        schedule.minimumFee = minimumFee;
        schedule.maximumFee = maximumFee;
        schedule.revision = revision;
        schedule.enabled = enabled;
        schedule.configured = true;

        emit FeeScheduleUpdated(
            assetId, inboundFeeBps, outboundFeeBps, minimumFee, maximumFee, revision
        );
    }

    function setFeeScheduleEnabled(bytes32 assetId, bool enabled)
        external
        onlyRole(Roles.ASSET_ADMIN)
    {
        FeeSchedule storage schedule = _requireSchedule(assetId);
        uint64 revision = _nextRevision(assetId, schedule.revision);
        schedule.enabled = enabled;
        schedule.revision = revision;
        emit FeeScheduleStatusChanged(assetId, enabled, revision);
    }

    function suspendFeeSchedule(bytes32 assetId) external onlyRole(Roles.GUARDIAN) {
        FeeSchedule storage schedule = _requireSchedule(assetId);
        uint64 revision = _nextRevision(assetId, schedule.revision);
        schedule.enabled = false;
        schedule.revision = revision;
        emit FeeScheduleStatusChanged(assetId, false, revision);
    }

    function quoteInboundFee(bytes32 assetId, uint256 grossAmount)
        external
        view
        returns (uint256 feeAmount, uint256 netAmount)
    {
        return _quote(assetId, grossAmount, true);
    }

    function quoteOutboundFee(bytes32 assetId, uint256 grossAmount)
        external
        view
        returns (uint256 feeAmount, uint256 netAmount)
    {
        return _quote(assetId, grossAmount, false);
    }

    function getFeeSchedule(bytes32 assetId) external view returns (FeeSchedule memory) {
        return _requireSchedule(assetId);
    }

    function _quote(bytes32 assetId, uint256 grossAmount, bool inbound)
        internal
        view
        returns (uint256 feeAmount, uint256 netAmount)
    {
        FeeSchedule storage schedule = _requireSchedule(assetId);
        if (!schedule.enabled) revert FeeScheduleDisabled(assetId);
        if (grossAmount == 0) return (0, 0);

        uint16 feeBps = inbound ? schedule.inboundFeeBps : schedule.outboundFeeBps;
        feeAmount = _mulBps(grossAmount, feeBps);
        if (feeAmount < schedule.minimumFee) feeAmount = schedule.minimumFee;
        if (schedule.maximumFee != 0 && feeAmount > schedule.maximumFee) {
            feeAmount = schedule.maximumFee;
        }
        if (feeAmount > grossAmount) {
            revert FeeExceedsTransfer(assetId, feeAmount, grossAmount);
        }
        netAmount = grossAmount - feeAmount;
    }

    function _requireSchedule(bytes32 assetId)
        internal
        view
        returns (FeeSchedule storage schedule)
    {
        schedule = _schedules[assetId];
        if (!schedule.configured) revert FeeScheduleNotConfigured(assetId);
    }

    function _validateSchedule(
        uint16 inboundFeeBps,
        uint16 outboundFeeBps,
        uint128 minimumFee,
        uint128 maximumFee
    ) internal pure {
        if (inboundFeeBps > MAX_FEE_BPS) revert InvalidFeeBps(inboundFeeBps);
        if (outboundFeeBps > MAX_FEE_BPS) revert InvalidFeeBps(outboundFeeBps);
        if (maximumFee != 0 && minimumFee > maximumFee) {
            revert InvalidFeeBounds(minimumFee, maximumFee);
        }
    }

    function _mulBps(uint256 amount, uint16 feeBps) internal pure returns (uint256) {
        // Split quotient and remainder to retain full-range uint256 support.
        uint256 wholeUnits = amount / BPS_DENOMINATOR;
        uint256 remainder = amount % BPS_DENOMINATOR;
        return wholeUnits * feeBps + remainder * feeBps / BPS_DENOMINATOR;
    }

    function _nextRevision(bytes32 assetId, uint64 current) internal pure returns (uint64) {
        if (current == type(uint64).max) revert RevisionOverflow(assetId);
        return current + 1;
    }
}
