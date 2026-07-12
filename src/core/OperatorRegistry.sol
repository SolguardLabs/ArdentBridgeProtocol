// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";

/// @title OperatorRegistry
/// @notice Maintains the weighted signer set used to authorize bridge settlements.
/// @dev Any mutation that changes signer eligibility advances `currentEpoch`. Attestations
///      produced for an earlier epoch are therefore invalidated immediately.
contract OperatorRegistry is AccessManaged {
    // -------------------------------------------------------------------------
    // Types
    // -------------------------------------------------------------------------

    struct OperatorRecord {
        uint96 weight;
        uint48 registeredAt;
        uint48 activatedAt;
        uint48 deactivatedAt;
        uint48 jailedUntil;
        uint48 lastHeartbeat;
        bool active;
        string metadataURI;
    }

    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------

    uint48 public constant MAX_HEARTBEAT_TIMEOUT = 30 days;
    uint48 public constant MAX_JAIL_DURATION = 365 days;
    uint256 public constant MAX_METADATA_LENGTH = 512;

    // -------------------------------------------------------------------------
    // Storage
    // -------------------------------------------------------------------------

    mapping(address operator => OperatorRecord record) private _records;
    mapping(address operator => bool registered) private _registered;
    address[] private _operators;

    /// @notice Version of the signer set accepted by the settlement verifier.
    uint64 public currentEpoch;

    /// @notice Sum of weights for records whose `active` flag is set.
    /// @dev Temporarily jailed or stale operators remain in this denominator. This prevents
    ///      administrative suspension or missed heartbeats from silently lowering quorum.
    uint256 public totalActiveWeight;

    /// @notice Maximum permitted time between operator heartbeats.
    /// @dev A value of zero disables heartbeat-based eligibility checks.
    uint48 public heartbeatTimeout;

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error ZeroOperator();
    error OperatorAlreadyRegistered(address operator);
    error OperatorNotRegistered(address operator);
    error OperatorAlreadyActive(address operator);
    error OperatorNotActive(address operator);
    error InvalidWeight();
    error WeightUnchanged();
    error InvalidJailPeriod(uint48 jailedUntil);
    error OperatorNotJailed(address operator);
    error MetadataTooLong(uint256 supplied, uint256 maximum);
    error InvalidHeartbeatTimeout(uint48 supplied);
    error IndexOutOfBounds(uint256 index, uint256 length);
    error EpochOverflow();

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event OperatorRegistered(
        address indexed operator, uint96 weight, string metadataURI, uint64 indexed epoch
    );
    event OperatorActivated(address indexed operator, uint96 weight, uint64 indexed epoch);
    event OperatorDeactivated(address indexed operator, uint96 weight, uint64 indexed epoch);
    event OperatorWeightUpdated(
        address indexed operator, uint96 previousWeight, uint96 newWeight, uint64 indexed epoch
    );
    event OperatorJailed(
        address indexed operator, uint48 jailedUntil, bytes32 indexed reason, uint64 indexed epoch
    );
    event OperatorUnjailed(address indexed operator, uint64 indexed epoch);
    event OperatorMetadataUpdated(address indexed operator, string metadataURI);
    event OperatorHeartbeat(address indexed operator, uint48 timestamp);
    event HeartbeatTimeoutUpdated(uint48 previousTimeout, uint48 newTimeout, uint64 indexed epoch);
    event EpochAdvanced(uint64 indexed previousEpoch, uint64 indexed newEpoch);

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(address authority_, uint48 initialHeartbeatTimeout) AccessManaged(authority_) {
        if (initialHeartbeatTimeout > MAX_HEARTBEAT_TIMEOUT) {
            revert InvalidHeartbeatTimeout(initialHeartbeatTimeout);
        }

        currentEpoch = 1;
        heartbeatTimeout = initialHeartbeatTimeout;
    }

    // -------------------------------------------------------------------------
    // Administrative lifecycle
    // -------------------------------------------------------------------------

    /// @notice Adds an operator record without activating it.
    function registerOperator(address operator, uint96 weight, string calldata metadataURI)
        external
        onlyRole(Roles.OPERATOR_ADMIN)
    {
        if (operator == address(0)) revert ZeroOperator();
        if (_registered[operator]) revert OperatorAlreadyRegistered(operator);
        if (weight == 0) revert InvalidWeight();
        _validateMetadata(metadataURI);

        uint48 timestamp = uint48(block.timestamp);
        _registered[operator] = true;
        _operators.push(operator);
        _records[operator] = OperatorRecord({
            weight: weight,
            registeredAt: timestamp,
            activatedAt: 0,
            deactivatedAt: 0,
            jailedUntil: 0,
            lastHeartbeat: timestamp,
            active: false,
            metadataURI: metadataURI
        });

        emit OperatorRegistered(operator, weight, metadataURI, currentEpoch);
    }

    /// @notice Activates a registered operator and advances the signer epoch.
    function activateOperator(address operator) external onlyRole(Roles.OPERATOR_ADMIN) {
        OperatorRecord storage record = _registeredRecord(operator);
        if (record.active) revert OperatorAlreadyActive(operator);

        uint48 timestamp = uint48(block.timestamp);
        record.active = true;
        record.activatedAt = timestamp;
        record.deactivatedAt = 0;
        record.lastHeartbeat = timestamp;
        totalActiveWeight += record.weight;

        uint64 epoch = _advanceEpoch();
        emit OperatorActivated(operator, record.weight, epoch);
    }

    /// @notice Deactivates an operator and removes its weight from the active denominator.
    function deactivateOperator(address operator) external onlyRole(Roles.OPERATOR_ADMIN) {
        OperatorRecord storage record = _registeredRecord(operator);
        if (!record.active) revert OperatorNotActive(operator);

        record.active = false;
        record.deactivatedAt = uint48(block.timestamp);
        totalActiveWeight -= record.weight;

        uint64 epoch = _advanceEpoch();
        emit OperatorDeactivated(operator, record.weight, epoch);
    }

    /// @notice Changes an operator's voting weight.
    function setOperatorWeight(address operator, uint96 newWeight)
        external
        onlyRole(Roles.OPERATOR_ADMIN)
    {
        if (newWeight == 0) revert InvalidWeight();
        OperatorRecord storage record = _registeredRecord(operator);
        uint96 previousWeight = record.weight;
        if (previousWeight == newWeight) revert WeightUnchanged();

        record.weight = newWeight;
        if (record.active) {
            totalActiveWeight = totalActiveWeight - previousWeight + newWeight;
        }

        uint64 epoch = _advanceEpoch();
        emit OperatorWeightUpdated(operator, previousWeight, newWeight, epoch);
    }

    /// @notice Temporarily excludes an operator from signing settlements.
    function jailOperator(address operator, uint48 jailedUntil, bytes32 reason)
        external
        onlyRole(Roles.OPERATOR_ADMIN)
    {
        OperatorRecord storage record = _registeredRecord(operator);
        uint256 maximum = block.timestamp + MAX_JAIL_DURATION;
        if (jailedUntil <= block.timestamp || jailedUntil > maximum) {
            revert InvalidJailPeriod(jailedUntil);
        }

        record.jailedUntil = jailedUntil;
        uint64 epoch = _advanceEpoch();
        emit OperatorJailed(operator, jailedUntil, reason, epoch);
    }

    /// @notice Clears an operator jail before its scheduled expiry.
    function unjailOperator(address operator) external onlyRole(Roles.OPERATOR_ADMIN) {
        OperatorRecord storage record = _registeredRecord(operator);
        if (record.jailedUntil <= block.timestamp) revert OperatorNotJailed(operator);

        record.jailedUntil = 0;
        uint64 epoch = _advanceEpoch();
        emit OperatorUnjailed(operator, epoch);
    }

    /// @notice Updates public metadata associated with an operator.
    function setOperatorMetadata(address operator, string calldata metadataURI)
        external
        onlyRole(Roles.OPERATOR_ADMIN)
    {
        _validateMetadata(metadataURI);
        OperatorRecord storage record = _registeredRecord(operator);
        record.metadataURI = metadataURI;
        emit OperatorMetadataUpdated(operator, metadataURI);
    }

    /// @notice Configures heartbeat freshness checks.
    function setHeartbeatTimeout(uint48 newTimeout) external onlyRole(Roles.OPERATOR_ADMIN) {
        if (newTimeout > MAX_HEARTBEAT_TIMEOUT) {
            revert InvalidHeartbeatTimeout(newTimeout);
        }

        uint48 previousTimeout = heartbeatTimeout;
        if (previousTimeout == newTimeout) revert InvalidHeartbeatTimeout(newTimeout);
        heartbeatTimeout = newTimeout;

        uint64 epoch = _advanceEpoch();
        emit HeartbeatTimeoutUpdated(previousTimeout, newTimeout, epoch);
    }

    // -------------------------------------------------------------------------
    // Operator actions
    // -------------------------------------------------------------------------

    /// @notice Records liveness for the calling operator.
    function heartbeat() external {
        OperatorRecord storage record = _registeredRecord(msg.sender);
        if (!record.active) revert OperatorNotActive(msg.sender);

        uint48 timestamp = uint48(block.timestamp);
        record.lastHeartbeat = timestamp;
        emit OperatorHeartbeat(msg.sender, timestamp);
    }

    // -------------------------------------------------------------------------
    // Read API
    // -------------------------------------------------------------------------

    function isRegistered(address operator) external view returns (bool) {
        return _registered[operator];
    }

    /// @notice Returns true when an operator may contribute settlement weight now.
    function isOperatorActive(address operator) public view returns (bool) {
        if (!_registered[operator]) return false;
        return _isEligible(_records[operator]);
    }

    function isOperatorJailed(address operator) public view returns (bool) {
        return _registered[operator] && _records[operator].jailedUntil > block.timestamp;
    }

    /// @notice Returns settlement weight, or zero when the operator is currently ineligible.
    function getActiveWeight(address operator) external view returns (uint96) {
        if (!_registered[operator]) return 0;
        OperatorRecord storage record = _records[operator];
        return _isEligible(record) ? record.weight : 0;
    }

    function getOperator(address operator) external view returns (OperatorRecord memory) {
        return _registeredRecord(operator);
    }

    function operatorCount() external view returns (uint256) {
        return _operators.length;
    }

    function operatorAt(uint256 index) external view returns (address) {
        uint256 length = _operators.length;
        if (index >= length) revert IndexOutOfBounds(index, length);
        return _operators[index];
    }

    // -------------------------------------------------------------------------
    // Internals
    // -------------------------------------------------------------------------

    function _registeredRecord(address operator)
        internal
        view
        returns (OperatorRecord storage record)
    {
        if (!_registered[operator]) revert OperatorNotRegistered(operator);
        return _records[operator];
    }

    function _isEligible(OperatorRecord storage record) internal view returns (bool) {
        if (!record.active || record.jailedUntil > block.timestamp) return false;

        uint48 timeout = heartbeatTimeout;
        return timeout == 0 || uint256(record.lastHeartbeat) + timeout >= block.timestamp;
    }

    function _validateMetadata(string calldata metadataURI) internal pure {
        uint256 length = bytes(metadataURI).length;
        if (length > MAX_METADATA_LENGTH) revert MetadataTooLong(length, MAX_METADATA_LENGTH);
    }

    function _advanceEpoch() internal returns (uint64 newEpoch) {
        uint64 previousEpoch = currentEpoch;
        if (previousEpoch == type(uint64).max) revert EpochOverflow();
        unchecked {
            newEpoch = previousEpoch + 1;
        }
        currentEpoch = newEpoch;
        emit EpochAdvanced(previousEpoch, newEpoch);
    }
}
