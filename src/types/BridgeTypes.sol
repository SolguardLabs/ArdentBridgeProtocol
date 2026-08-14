// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title BridgeTypes
/// @notice Shared value types used by registry, accounting and settlement modules.
library BridgeTypes {
    string internal constant VERSION = "1.0.0";

    enum AssetMode {
        MintBurn,
        LockRelease
    }

    enum ReceiptDirection {
        Inbound,
        Outbound
    }

    enum ReceiptStatus {
        None,
        Pending,
        Finalized,
        Cancelled
    }

    /// @notice Registry configuration for an asset route.
    struct AssetConfig {
        address localToken;
        address wrappedToken;
        bytes32 originDomain;
        bytes32 remoteAsset;
        uint8 decimals;
        uint128 minTransfer;
        uint128 maxTransfer;
        AssetMode mode;
        bool inboundEnabled;
        bool outboundEnabled;
    }

    /// @notice Canonical message attested by operators for inbound settlement.
    struct InboundMessage {
        bytes32 messageId;
        bytes32 sourceDomain;
        bytes32 sourceBridge;
        bytes32 remoteAsset;
        address recipient;
        uint256 amount;
        uint64 nonce;
        uint48 deadline;
    }

    /// @notice Operator identity paired with its serialized ECDSA signature.
    struct OperatorSignature {
        address operator;
        bytes signature;
    }

    /// @notice Canonical representation of a user-initiated outbound transfer.
    struct OutboundRequest {
        bytes32 requestId;
        bytes32 assetId;
        address sender;
        bytes32 recipient;
        uint256 amount;
        bytes32 destinationDomain;
        uint64 nonce;
        uint48 createdAt;
    }

    /// @notice Persistent bridge receipt exposed to indexers and clients.
    struct BridgeReceipt {
        bytes32 receiptId;
        bytes32 assetId;
        bytes32 remoteDomain;
        address account;
        bytes32 counterparty;
        uint256 amount;
        uint64 nonce;
        uint48 createdAt;
        uint48 updatedAt;
        ReceiptDirection direction;
        ReceiptStatus status;
    }
}
