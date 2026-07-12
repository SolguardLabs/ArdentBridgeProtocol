// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";
import { BridgeTypes } from "../types/BridgeTypes.sol";
import { ECDSA } from "../libraries/ECDSA.sol";
import { OperatorRegistry } from "./OperatorRegistry.sol";

/// @title SettlementVerifier
/// @notice Validates weighted operator attestations and prevents their reuse.
/// @dev Signatures use an EIP-712 digest scoped to this verifier, this chain, the payload,
///      and the exact operator-set epoch.
contract SettlementVerifier is AccessManaged {
    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------

    uint16 public constant BPS_DENOMINATOR = 10_000;
    uint16 public constant MIN_QUORUM_BPS = 5001;
    uint16 public constant MAX_SIGNATURES = 256;

    bytes32 public constant DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );
    bytes32 public constant ATTESTATION_TYPEHASH =
        keccak256("SettlementAttestation(bytes32 payloadHash,uint64 operatorEpoch)");
    bytes32 public constant NAME_HASH = keccak256("ArdentBridgeSettlementVerifier");
    bytes32 public constant VERSION_HASH = keccak256("1");

    // -------------------------------------------------------------------------
    // Immutables and storage
    // -------------------------------------------------------------------------

    OperatorRegistry public immutable operatorRegistry;
    uint256 private immutable _deploymentChainId;
    bytes32 private immutable _deploymentDomainSeparator;

    /// @notice Required fraction of the active signer weight.
    uint16 public quorumBps;

    /// @notice Absolute quorum floor, applied after the basis-point calculation.
    uint256 public minimumQuorumWeight;

    /// @notice Digests already accepted by the bridge.
    mapping(bytes32 digest => bool consumed) public consumedAttestations;

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error ZeroRegistry();
    error EmptyPayloadHash();
    error InvalidQuorumBps(uint16 supplied);
    error QuorumConfigurationUnchanged();
    error WrongOperatorEpoch(uint64 supplied, uint64 current);
    error NoActiveOperatorWeight();
    error EmptySignatureSet();
    error TooManySignatures(uint256 supplied, uint256 maximum);
    error SignaturesNotStrictlyOrdered(address previous, address current);
    error SignerMismatch(address declaredOperator, address recoveredOperator);
    error InactiveOperator(address operator);
    error InsufficientWeight(uint256 signedWeight, uint256 requiredWeight);
    error AttestationAlreadyConsumed(bytes32 digest);

    // -------------------------------------------------------------------------
    // Events
    // -------------------------------------------------------------------------

    event QuorumConfigurationUpdated(
        uint16 previousQuorumBps,
        uint16 newQuorumBps,
        uint256 previousMinimumWeight,
        uint256 newMinimumWeight
    );
    event AttestationConsumed(
        bytes32 indexed digest,
        bytes32 indexed payloadHash,
        uint64 indexed operatorEpoch,
        uint256 signedWeight,
        uint256 requiredWeight,
        uint256 signatureCount
    );

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    constructor(
        address authority_,
        address operatorRegistry_,
        uint16 initialQuorumBps,
        uint256 initialMinimumQuorumWeight
    ) AccessManaged(authority_) {
        if (operatorRegistry_ == address(0)) revert ZeroRegistry();
        _validateQuorumBps(initialQuorumBps);

        operatorRegistry = OperatorRegistry(operatorRegistry_);
        quorumBps = initialQuorumBps;
        minimumQuorumWeight = initialMinimumQuorumWeight;

        _deploymentChainId = block.chainid;
        _deploymentDomainSeparator = _buildDomainSeparator();
    }

    // -------------------------------------------------------------------------
    // Configuration
    // -------------------------------------------------------------------------

    /// @notice Updates both relative and absolute quorum requirements atomically.
    function setQuorumConfiguration(uint16 newQuorumBps, uint256 newMinimumQuorumWeight)
        external
        onlyRole(Roles.GOVERNOR)
    {
        _validateQuorumBps(newQuorumBps);

        uint16 previousQuorumBps = quorumBps;
        uint256 previousMinimumWeight = minimumQuorumWeight;
        if (previousQuorumBps == newQuorumBps && previousMinimumWeight == newMinimumQuorumWeight) {
            revert QuorumConfigurationUnchanged();
        }

        quorumBps = newQuorumBps;
        minimumQuorumWeight = newMinimumQuorumWeight;

        emit QuorumConfigurationUpdated(
            previousQuorumBps, newQuorumBps, previousMinimumWeight, newMinimumQuorumWeight
        );
    }

    // -------------------------------------------------------------------------
    // Verification
    // -------------------------------------------------------------------------

    /// @notice Verifies an attestation, marks its digest consumed, and returns signed weight.
    /// @dev Only the bridge execution component can mutate replay state.
    function verifyAndConsume(
        bytes32 payloadHash,
        uint64 operatorEpoch,
        BridgeTypes.OperatorSignature[] calldata signatures
    ) external onlyRole(Roles.BRIDGE) returns (bytes32 digest, uint256 signedWeight) {
        digest = attestationDigest(payloadHash, operatorEpoch);
        if (consumedAttestations[digest]) revert AttestationAlreadyConsumed(digest);

        uint256 required;
        (signedWeight, required) = _verify(digest, operatorEpoch, signatures);
        consumedAttestations[digest] = true;

        emit AttestationConsumed(
            digest, payloadHash, operatorEpoch, signedWeight, required, signatures.length
        );
    }

    /// @notice Performs the same signature and quorum checks without consuming the digest.
    function verify(
        bytes32 payloadHash,
        uint64 operatorEpoch,
        BridgeTypes.OperatorSignature[] calldata signatures
    ) external view returns (bytes32 digest, uint256 signedWeight, uint256 required) {
        digest = attestationDigest(payloadHash, operatorEpoch);
        if (consumedAttestations[digest]) revert AttestationAlreadyConsumed(digest);
        (signedWeight, required) = _verify(digest, operatorEpoch, signatures);
    }

    /// @notice Computes the current required weight using ceiling division.
    function requiredQuorumWeight() public view returns (uint256 required) {
        uint256 activeWeight = operatorRegistry.totalActiveWeight();
        if (activeWeight == 0) return minimumQuorumWeight;

        required = (activeWeight * quorumBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
        uint256 floor = minimumQuorumWeight;
        if (required < floor) required = floor;
    }

    function _verify(
        bytes32 digest,
        uint64 operatorEpoch,
        BridgeTypes.OperatorSignature[] calldata signatures
    ) internal view returns (uint256 signedWeight, uint256 required) {
        uint64 current = operatorRegistry.currentEpoch();
        if (operatorEpoch != current) revert WrongOperatorEpoch(operatorEpoch, current);

        uint256 activeWeight = operatorRegistry.totalActiveWeight();
        if (activeWeight == 0) revert NoActiveOperatorWeight();

        uint256 length = signatures.length;
        if (length == 0) revert EmptySignatureSet();
        if (length > MAX_SIGNATURES) revert TooManySignatures(length, MAX_SIGNATURES);

        address previous;
        for (uint256 i; i < length; ++i) {
            BridgeTypes.OperatorSignature calldata provided = signatures[i];
            address declared = provided.operator;
            if (declared <= previous) {
                revert SignaturesNotStrictlyOrdered(previous, declared);
            }

            address recovered = ECDSA.recover(digest, provided.signature);
            if (recovered != declared) revert SignerMismatch(declared, recovered);

            uint96 weight = operatorRegistry.getActiveWeight(declared);
            if (weight == 0) revert InactiveOperator(declared);
            signedWeight += weight;
            previous = declared;
        }

        required = (activeWeight * quorumBps + BPS_DENOMINATOR - 1) / BPS_DENOMINATOR;
        uint256 floor = minimumQuorumWeight;
        if (required < floor) required = floor;
        if (signedWeight < required) revert InsufficientWeight(signedWeight, required);
    }

    // -------------------------------------------------------------------------
    // Hashing
    // -------------------------------------------------------------------------

    function domainSeparator() public view returns (bytes32) {
        return
            block.chainid == _deploymentChainId
                ? _deploymentDomainSeparator
                : _buildDomainSeparator();
    }

    function attestationStructHash(bytes32 payloadHash, uint64 operatorEpoch)
        public
        pure
        returns (bytes32)
    {
        if (payloadHash == bytes32(0)) revert EmptyPayloadHash();
        return keccak256(abi.encode(ATTESTATION_TYPEHASH, payloadHash, operatorEpoch));
    }

    function attestationDigest(bytes32 payloadHash, uint64 operatorEpoch)
        public
        view
        returns (bytes32)
    {
        bytes32 structHash = attestationStructHash(payloadHash, operatorEpoch);
        return ECDSA.toTypedDataHash(domainSeparator(), structHash);
    }

    function _buildDomainSeparator() internal view returns (bytes32) {
        return keccak256(
            abi.encode(DOMAIN_TYPEHASH, NAME_HASH, VERSION_HASH, block.chainid, address(this))
        );
    }

    function _validateQuorumBps(uint16 supplied) internal pure {
        if (supplied < MIN_QUORUM_BPS || supplied > BPS_DENOMINATOR) {
            revert InvalidQuorumBps(supplied);
        }
    }
}
