// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ArdentBridge } from "../ArdentBridge.sol";
import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";
import { AssetRegistry } from "../core/AssetRegistry.sol";
import { BridgeAccounting } from "../core/BridgeAccounting.sol";
import { DailyRateLimiter } from "../core/DailyRateLimiter.sol";
import { OperatorRegistry } from "../core/OperatorRegistry.sol";
import { ReserveVault } from "../core/ReserveVault.sol";
import { SettlementVerifier } from "../core/SettlementVerifier.sol";
import { BridgeTypes } from "../types/BridgeTypes.sol";

/// @title BridgeCheckpointRegistry
/// @notice Append-only reconciliation chain for asset, flow, reserve, and operator state.
contract BridgeCheckpointRegistry is AccessManaged {
    struct Checkpoint {
        uint256 sequence;
        bytes32 assetId;
        bytes32 stateDigest;
        bytes32 remoteStateRoot;
        bytes32 configurationDigest;
        bytes32 previousCheckpoint;
        bytes32 checkpointDigest;
        uint64 blockNumber;
        uint64 timestamp;
    }

    bytes32 public constant DOMAIN = keccak256("ARDENT_CHECKPOINT_V1");

    ArdentBridge public immutable bridge;
    AssetRegistry public immutable assetRegistry;
    DailyRateLimiter public immutable rateLimiter;
    BridgeAccounting public immutable accounting;
    ReserveVault public immutable reserveVault;
    OperatorRegistry public immutable operatorRegistry;
    SettlementVerifier public immutable settlementVerifier;

    uint256 public latestSequence;
    bytes32 public latestCheckpointDigest;
    mapping(uint256 sequence => Checkpoint checkpoint) private _checkpoints;

    error ZeroAddress();
    error InvalidIdentifier();
    error ValueOverflow(uint256 value);
    error CheckpointMismatch(bytes32 expected, bytes32 observed);

    event CheckpointCaptured(
        uint256 indexed sequence,
        bytes32 indexed assetId,
        bytes32 indexed checkpointDigest,
        bytes32 stateDigest,
        bytes32 remoteStateRoot,
        bytes32 configurationDigest
    );

    constructor(
        address authority_,
        address bridge_,
        address assetRegistry_,
        address rateLimiter_,
        address accounting_,
        address reserveVault_,
        address operatorRegistry_,
        address settlementVerifier_
    ) AccessManaged(authority_) {
        if (
            bridge_ == address(0) || assetRegistry_ == address(0) || rateLimiter_ == address(0)
                || accounting_ == address(0) || reserveVault_ == address(0)
                || operatorRegistry_ == address(0) || settlementVerifier_ == address(0)
        ) revert ZeroAddress();
        bridge = ArdentBridge(bridge_);
        assetRegistry = AssetRegistry(assetRegistry_);
        rateLimiter = DailyRateLimiter(rateLimiter_);
        accounting = BridgeAccounting(accounting_);
        reserveVault = ReserveVault(reserveVault_);
        operatorRegistry = OperatorRegistry(operatorRegistry_);
        settlementVerifier = SettlementVerifier(settlementVerifier_);
    }

    function capture(bytes32 assetId, bytes32 remoteStateRoot, bytes32 configurationDigest)
        external
        onlyRole(Roles.KEEPER)
        returns (Checkpoint memory checkpoint_)
    {
        if (
            assetId == bytes32(0) || remoteStateRoot == bytes32(0)
                || configurationDigest == bytes32(0)
        ) revert InvalidIdentifier();
        if (block.number > type(uint64).max) revert ValueOverflow(block.number);
        if (block.timestamp > type(uint64).max) revert ValueOverflow(block.timestamp);

        uint256 sequence = latestSequence + 1;
        bytes32 stateDigest = currentStateDigest(assetId);
        bytes32 previous = latestCheckpointDigest;
        bytes32 digest = keccak256(
            abi.encode(
                DOMAIN,
                block.chainid,
                address(this),
                sequence,
                assetId,
                stateDigest,
                remoteStateRoot,
                configurationDigest,
                previous,
                block.number,
                block.timestamp,
                BridgeTypes.VERSION
            )
        );
        checkpoint_ = Checkpoint({
            sequence: sequence,
            assetId: assetId,
            stateDigest: stateDigest,
            remoteStateRoot: remoteStateRoot,
            configurationDigest: configurationDigest,
            previousCheckpoint: previous,
            checkpointDigest: digest,
            blockNumber: uint64(block.number),
            timestamp: uint64(block.timestamp)
        });
        _checkpoints[sequence] = checkpoint_;
        latestSequence = sequence;
        latestCheckpointDigest = digest;
        emit CheckpointCaptured(
            sequence, assetId, digest, stateDigest, remoteStateRoot, configurationDigest
        );
    }

    function currentStateDigest(bytes32 assetId) public view returns (bytes32) {
        BridgeTypes.AssetConfig memory config = assetRegistry.getAsset(assetId);
        DailyRateLimiter.RateLimitPolicy memory policy = rateLimiter.getPolicy(assetId);
        DailyRateLimiter.DailyBucket memory bucket = rateLimiter.getCurrentBucket(assetId);
        BridgeAccounting.AssetTotals memory totals = accounting.getAssetTotals(assetId);
        ReserveVault.AssetReserve memory reserve;
        if (reserveVault.isAssetRegistered(assetId)) reserve = reserveVault.getReserve(assetId);

        bytes32 accountingDigest = keccak256(abi.encode(config, policy, bucket, totals, reserve));
        bytes32 controlDigest = keccak256(
            abi.encode(
                bridge.trustedRemoteBridge(config.originDomain),
                bridge.inboundPaused(),
                bridge.outboundPaused(),
                operatorRegistry.currentEpoch(),
                operatorRegistry.totalActiveWeight(),
                operatorRegistry.heartbeatTimeout(),
                settlementVerifier.quorumBps(),
                settlementVerifier.minimumQuorumWeight()
            )
        );
        return keccak256(
            abi.encode(
                block.chainid,
                address(bridge),
                assetId,
                accountingDigest,
                controlDigest,
                BridgeTypes.VERSION
            )
        );
    }

    function checkpointAt(uint256 sequence) external view returns (Checkpoint memory) {
        return _checkpoints[sequence];
    }

    function requireCurrent(uint256 sequence)
        external
        view
        returns (Checkpoint memory checkpoint_)
    {
        checkpoint_ = _checkpoints[sequence];
        bytes32 observed = currentStateDigest(checkpoint_.assetId);
        if (checkpoint_.stateDigest != observed) {
            revert CheckpointMismatch(checkpoint_.stateDigest, observed);
        }
    }

    function version() external pure returns (string memory) {
        return BridgeTypes.VERSION;
    }
}
