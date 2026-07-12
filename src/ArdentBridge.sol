// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "./access/ProtocolAccessManager.sol";
import { BridgeTypes } from "./types/BridgeTypes.sol";
import { ArdentWrappedAsset } from "./tokens/ArdentWrappedAsset.sol";
import { AssetRegistry } from "./core/AssetRegistry.sol";
import { BridgeAccounting } from "./core/BridgeAccounting.sol";
import { BridgeReceipt } from "./core/BridgeReceipt.sol";
import { DailyRateLimiter } from "./core/DailyRateLimiter.sol";
import { FeeController } from "./core/FeeController.sol";
import { ReserveVault } from "./core/ReserveVault.sol";
import { SettlementVerifier } from "./core/SettlementVerifier.sol";

/// @title ArdentBridge
/// @notice Coordinates operator-attested transfers between local and remote asset domains.
contract ArdentBridge is AccessManaged {
    bytes32 public constant INBOUND_TYPEHASH = keccak256(
        "InboundTransfer(bytes32 messageId,bytes32 assetId,bytes32 sourceDomain,bytes32 sourceBridge,bytes32 remoteAsset,address recipient,uint256 amount,uint64 nonce,uint48 deadline,uint256 destinationChain,address destinationBridge)"
    );
    bytes32 public constant OUTBOUND_TYPEHASH = keccak256(
        "OutboundTransfer(bytes32 assetId,address sender,bytes32 recipient,uint256 amount,bytes32 destinationDomain,bytes32 destinationBridge,bytes32 remoteAsset,uint64 nonce,uint256 sourceChain,address sourceBridge)"
    );
    bytes32 public constant FINALIZATION_TYPEHASH = keccak256(
        "OutboundFinalization(uint256 receiptTokenId,bytes32 transferId,bytes32 assetId,bytes32 remoteDomain,bytes32 remoteBridge,bytes32 remoteAsset,bytes32 remoteRecipient,uint256 grossAmount,uint256 netAmount,bytes32 remoteTxHash,uint256 sourceChain,address sourceBridge)"
    );
    bytes32 public constant CANCELLATION_TYPEHASH = keccak256(
        "OutboundCancellation(uint256 receiptTokenId,bytes32 transferId,bytes32 assetId,bytes32 remoteDomain,bytes32 remoteBridge,bytes32 remoteAsset,bytes32 remoteRecipient,uint256 grossAmount,uint256 netAmount,bytes32 reasonHash,uint256 sourceChain,address sourceBridge)"
    );

    uint256 private constant BPS_DENOMINATOR = 10_000;

    struct OutboundRouteSnapshot {
        bytes32 remoteBridge;
        bytes32 remoteAsset;
        uint64 burnDay;
        uint256 burnCredit;
    }

    struct OutboundContext {
        bytes32 assetId;
        bytes32 destinationDomain;
        bytes32 remoteRecipient;
        bytes32 destinationBridge;
        bytes32 remoteAsset;
        uint256 amount;
        uint256 feeAmount;
        uint256 netAmount;
        uint64 nonce;
        uint64 burnDay;
        uint256 burnCredit;
        bytes32 transferId;
    }

    AssetRegistry public immutable assetRegistry;
    DailyRateLimiter public immutable rateLimiter;
    FeeController public immutable feeController;
    SettlementVerifier public immutable settlementVerifier;
    BridgeReceipt public immutable receiptToken;
    ReserveVault public immutable reserveVault;
    BridgeAccounting public immutable accounting;

    mapping(bytes32 domain => bytes32 bridgeId) public trustedRemoteBridge;
    mapping(bytes32 messageId => bool processed) public processedInboundMessages;
    mapping(bytes32 nonceKey => bool processed) public processedInboundNonces;
    mapping(bytes32 remoteTxHash => bool processed) public processedRemoteExecutions;
    mapping(bytes32 transferId => OutboundRouteSnapshot route) public outboundRouteSnapshots;
    mapping(bytes32 assetId => uint64 nonce) public outboundNonces;

    bool public inboundPaused;
    bool public outboundPaused;
    uint256 private _entered;

    error ZeroAddress();
    error InvalidIdentifier();
    error InvalidRecipient();
    error InvalidMessage();
    error MessageExpired(uint48 deadline, uint256 currentTimestamp);
    error MessageAlreadyProcessed(bytes32 messageId);
    error InboundNonceAlreadyProcessed(bytes32 sourceDomain, bytes32 sourceBridge, uint64 nonce);
    error RemoteExecutionAlreadyProcessed(bytes32 remoteTxHash);
    error RemoteBridgeNotConfigured(bytes32 domain);
    error UntrustedRemoteBridge(bytes32 domain, bytes32 supplied, bytes32 expected);
    error DirectionPaused(BridgeTypes.ReceiptDirection direction);
    error DirectionAlreadyPaused(BridgeTypes.ReceiptDirection direction);
    error DirectionNotPaused(BridgeTypes.ReceiptDirection direction);
    error InvalidReceipt(uint256 tokenId);
    error MissingRouteSnapshot(bytes32 transferId);
    error AssetEndpointMismatch(bytes32 assetId, address configured, address registered);
    error InvalidNetAmount();
    error NonceOverflow(bytes32 assetId);
    error ReentrantCall();

    event RemoteBridgeConfigured(
        bytes32 indexed domain, bytes32 indexed previousBridge, bytes32 indexed newBridge
    );
    event DirectionPauseUpdated(BridgeTypes.ReceiptDirection indexed direction, bool paused);
    event InboundSettled(
        bytes32 indexed messageId,
        bytes32 indexed assetId,
        uint256 indexed receiptTokenId,
        address recipient,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount
    );
    event OutboundInitiated(
        bytes32 indexed transferId,
        bytes32 indexed assetId,
        uint256 indexed receiptTokenId,
        address sender,
        bytes32 remoteRecipient,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount,
        bytes32 remoteBridge,
        bytes32 remoteAsset
    );
    event OutboundFinalized(
        bytes32 indexed transferId, uint256 indexed receiptTokenId, bytes32 indexed remoteTxHash
    );
    event OutboundCancelled(
        bytes32 indexed transferId,
        uint256 indexed receiptTokenId,
        bytes32 indexed reasonHash,
        address refundRecipient,
        uint256 refundAmount
    );

    modifier nonReentrant() {
        if (_entered != 0) revert ReentrantCall();
        _entered = 1;
        _;
        _entered = 0;
    }

    constructor(
        address authority_,
        address assetRegistry_,
        address rateLimiter_,
        address feeController_,
        address settlementVerifier_,
        address receiptToken_,
        address reserveVault_,
        address accounting_
    ) AccessManaged(authority_) {
        if (
            assetRegistry_ == address(0) || rateLimiter_ == address(0)
                || feeController_ == address(0) || settlementVerifier_ == address(0)
                || receiptToken_ == address(0) || reserveVault_ == address(0)
                || accounting_ == address(0)
        ) revert ZeroAddress();

        assetRegistry = AssetRegistry(assetRegistry_);
        rateLimiter = DailyRateLimiter(rateLimiter_);
        feeController = FeeController(feeController_);
        settlementVerifier = SettlementVerifier(settlementVerifier_);
        receiptToken = BridgeReceipt(receiptToken_);
        reserveVault = ReserveVault(reserveVault_);
        accounting = BridgeAccounting(accounting_);
    }

    function setRemoteBridge(bytes32 domain, bytes32 bridgeId)
        external
        onlyRole(Roles.ASSET_ADMIN)
    {
        if (domain == bytes32(0) || bridgeId == bytes32(0)) {
            revert InvalidIdentifier();
        }
        bytes32 previous = trustedRemoteBridge[domain];
        trustedRemoteBridge[domain] = bridgeId;
        emit RemoteBridgeConfigured(domain, previous, bridgeId);
    }

    function removeRemoteBridge(bytes32 domain) external onlyRole(Roles.ASSET_ADMIN) {
        bytes32 previous = trustedRemoteBridge[domain];
        if (previous == bytes32(0)) revert RemoteBridgeNotConfigured(domain);
        delete trustedRemoteBridge[domain];
        emit RemoteBridgeConfigured(domain, previous, bytes32(0));
    }

    function pauseInbound() external onlyRole(Roles.GUARDIAN) {
        if (inboundPaused) {
            revert DirectionAlreadyPaused(BridgeTypes.ReceiptDirection.Inbound);
        }
        inboundPaused = true;
        emit DirectionPauseUpdated(BridgeTypes.ReceiptDirection.Inbound, true);
    }

    function pauseOutbound() external onlyRole(Roles.GUARDIAN) {
        if (outboundPaused) {
            revert DirectionAlreadyPaused(BridgeTypes.ReceiptDirection.Outbound);
        }
        outboundPaused = true;
        emit DirectionPauseUpdated(BridgeTypes.ReceiptDirection.Outbound, true);
    }

    function unpauseInbound() external onlyRole(Roles.GOVERNOR) {
        if (!inboundPaused) revert DirectionNotPaused(BridgeTypes.ReceiptDirection.Inbound);
        inboundPaused = false;
        emit DirectionPauseUpdated(BridgeTypes.ReceiptDirection.Inbound, false);
    }

    function unpauseOutbound() external onlyRole(Roles.GOVERNOR) {
        if (!outboundPaused) revert DirectionNotPaused(BridgeTypes.ReceiptDirection.Outbound);
        outboundPaused = false;
        emit DirectionPauseUpdated(BridgeTypes.ReceiptDirection.Outbound, false);
    }

    /// @notice Executes a finalized remote transfer and issues its local receipt.
    function submitInbound(
        BridgeTypes.InboundMessage calldata message,
        uint64 operatorEpoch,
        BridgeTypes.OperatorSignature[] calldata signatures
    ) external nonReentrant returns (uint256 receiptTokenId) {
        if (inboundPaused) revert DirectionPaused(BridgeTypes.ReceiptDirection.Inbound);
        _validateInboundMessage(message);
        if (processedInboundMessages[message.messageId]) {
            revert MessageAlreadyProcessed(message.messageId);
        }

        bytes32 expectedBridge = trustedRemoteBridge[message.sourceDomain];
        if (expectedBridge == bytes32(0)) revert RemoteBridgeNotConfigured(message.sourceDomain);
        if (message.sourceBridge != expectedBridge) {
            revert UntrustedRemoteBridge(message.sourceDomain, message.sourceBridge, expectedBridge);
        }
        bytes32 nonceKey =
            inboundNonceKey(message.sourceDomain, message.sourceBridge, message.nonce);
        if (processedInboundNonces[nonceKey]) {
            revert InboundNonceAlreadyProcessed(
                message.sourceDomain, message.sourceBridge, message.nonce
            );
        }

        bytes32 assetId = assetRegistry.assetForRoute(message.sourceDomain, message.remoteAsset);
        assetRegistry.validateInbound(
            assetId, message.sourceDomain, message.remoteAsset, message.amount
        );
        settlementVerifier.verifyAndConsume(
            inboundPayloadHash(message, assetId), operatorEpoch, signatures
        );
        processedInboundMessages[message.messageId] = true;
        processedInboundNonces[nonceKey] = true;

        uint256 feeAmount;
        uint256 netAmount;
        (receiptTokenId, feeAmount, netAmount) = _executeInbound(message, assetId);

        emit InboundSettled(
            message.messageId,
            assetId,
            receiptTokenId,
            message.recipient,
            message.amount,
            netAmount,
            feeAmount
        );
    }

    /// @notice Burns or locks local value and creates a receipt for remote execution.
    function initiateOutbound(
        bytes32 assetId,
        bytes32 destinationDomain,
        bytes32 remoteRecipient,
        uint256 amount
    ) external nonReentrant returns (uint256 receiptTokenId, bytes32 transferId) {
        if (outboundPaused) {
            revert DirectionPaused(BridgeTypes.ReceiptDirection.Outbound);
        }
        OutboundContext memory ctx =
            _prepareOutboundContext(assetId, destinationDomain, remoteRecipient, amount);
        _recordAndSettleOutbound(ctx, msg.sender);
        receiptTokenId = _mintOutboundReceipt(ctx, msg.sender);
        transferId = ctx.transferId;

        emit OutboundInitiated(
            transferId,
            ctx.assetId,
            receiptTokenId,
            msg.sender,
            ctx.remoteRecipient,
            ctx.amount,
            ctx.netAmount,
            ctx.feeAmount,
            ctx.destinationBridge,
            ctx.remoteAsset
        );
    }

    /// @notice Marks a pending outbound receipt as executed in its remote domain.
    function finalizeOutbound(
        uint256 receiptTokenId,
        bytes32 remoteTxHash,
        uint64 operatorEpoch,
        BridgeTypes.OperatorSignature[] calldata signatures
    ) external nonReentrant {
        if (outboundPaused) {
            revert DirectionPaused(BridgeTypes.ReceiptDirection.Outbound);
        }
        if (remoteTxHash == bytes32(0)) revert InvalidIdentifier();

        BridgeReceipt.ReceiptRecord memory record = _requirePendingOutbound(receiptTokenId);
        OutboundRouteSnapshot memory route = _routeSnapshot(record.transferId);
        bytes32 executionKey =
            remoteExecutionKey(record.remoteDomain, route.remoteBridge, remoteTxHash);
        if (processedRemoteExecutions[executionKey]) {
            revert RemoteExecutionAlreadyProcessed(remoteTxHash);
        }

        bytes32 payloadHash = _finalizationPayloadHash(receiptTokenId, record, route, remoteTxHash);
        settlementVerifier.verifyAndConsume(payloadHash, operatorEpoch, signatures);
        processedRemoteExecutions[executionKey] = true;
        receiptToken.finalizeReceipt(receiptTokenId);
        accounting.finalizeOperation(record.transferId);
        emit OutboundFinalized(record.transferId, receiptTokenId, remoteTxHash);
    }

    /// @notice Cancels a pending outbound transfer after an operator-attested remote failure.
    function cancelOutbound(
        uint256 receiptTokenId,
        bytes32 reasonHash,
        uint64 operatorEpoch,
        BridgeTypes.OperatorSignature[] calldata signatures
    ) external nonReentrant {
        if (reasonHash == bytes32(0)) {
            revert InvalidIdentifier();
        }

        BridgeReceipt.ReceiptRecord memory record = _requirePendingOutbound(receiptTokenId);
        OutboundRouteSnapshot memory route = _routeSnapshot(record.transferId);
        bytes32 payloadHash = _cancellationPayloadHash(receiptTokenId, record, route, reasonHash);
        settlementVerifier.verifyAndConsume(payloadHash, operatorEpoch, signatures);

        address refundRecipient = receiptToken.ownerOf(receiptTokenId);
        receiptToken.cancelReceipt(receiptTokenId);
        accounting.cancelOperation(record.transferId);
        rateLimiter.restoreBurnCredit(
            record.assetId, route.burnDay, record.grossAmount, route.burnCredit
        );
        _refundOutboundValue(record, refundRecipient);

        emit OutboundCancelled(
            record.transferId, receiptTokenId, reasonHash, refundRecipient, record.netAmount
        );
    }

    function inboundPayloadHash(BridgeTypes.InboundMessage calldata message, bytes32 assetId)
        public
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                INBOUND_TYPEHASH,
                message.messageId,
                assetId,
                message.sourceDomain,
                message.sourceBridge,
                message.remoteAsset,
                message.recipient,
                message.amount,
                message.nonce,
                message.deadline,
                block.chainid,
                address(this)
            )
        );
    }

    function inboundNonceKey(bytes32 sourceDomain, bytes32 sourceBridge, uint64 nonce)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(sourceDomain, sourceBridge, nonce));
    }

    function outboundTransferId(
        bytes32 assetId,
        address sender,
        bytes32 remoteRecipient,
        uint256 amount,
        bytes32 destinationDomain,
        bytes32 destinationBridge,
        bytes32 remoteAsset,
        uint64 nonce
    ) public view returns (bytes32) {
        return keccak256(
            abi.encode(
                OUTBOUND_TYPEHASH,
                assetId,
                sender,
                remoteRecipient,
                amount,
                destinationDomain,
                destinationBridge,
                remoteAsset,
                nonce,
                block.chainid,
                address(this)
            )
        );
    }

    function finalizationPayloadHash(
        uint256 receiptTokenId,
        BridgeReceipt.ReceiptRecord memory record,
        bytes32 remoteTxHash
    ) public view returns (bytes32) {
        return _finalizationPayloadHash(
            receiptTokenId, record, _routeSnapshot(record.transferId), remoteTxHash
        );
    }

    function cancellationPayloadHash(
        uint256 receiptTokenId,
        BridgeReceipt.ReceiptRecord memory record,
        bytes32 reasonHash
    ) public view returns (bytes32) {
        return _cancellationPayloadHash(
            receiptTokenId, record, _routeSnapshot(record.transferId), reasonHash
        );
    }

    function remoteExecutionKey(bytes32 remoteDomain, bytes32 remoteBridge, bytes32 remoteTxHash)
        public
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(remoteDomain, remoteBridge, remoteTxHash));
    }

    function _settleInboundValue(
        BridgeTypes.AssetConfig memory config,
        bytes32 assetId,
        address recipient,
        uint256 netAmount,
        uint256 feeAmount
    ) internal returns (uint256 mintedAmount) {
        address treasury = feeController.treasury();
        if (config.mode == BridgeTypes.AssetMode.MintBurn) {
            ArdentWrappedAsset wrapped = ArdentWrappedAsset(config.wrappedToken);
            wrapped.mint(recipient, netAmount);
            if (feeAmount != 0) wrapped.mint(treasury, feeAmount);
            return netAmount + feeAmount;
        }

        _assertReserveToken(assetId, config.localToken);
        reserveVault.release(assetId, recipient, netAmount);
        if (feeAmount != 0) reserveVault.release(assetId, treasury, feeAmount);
    }

    function _executeInbound(BridgeTypes.InboundMessage calldata message, bytes32 assetId)
        internal
        returns (uint256 receiptTokenId, uint256 feeAmount, uint256 netAmount)
    {
        rateLimiter.recordMint(assetId, message.amount);
        (feeAmount, netAmount) = feeController.quoteInboundFee(assetId, message.amount);
        if (netAmount == 0) revert InvalidNetAmount();

        BridgeTypes.AssetConfig memory config = assetRegistry.getAsset(assetId);
        uint256 mintedAmount =
            _settleInboundValue(config, assetId, message.recipient, netAmount, feeAmount);
        accounting.recordInbound(
            message.messageId, assetId, message.amount, netAmount, feeAmount, mintedAmount
        );

        receiptTokenId = _mintInboundReceipt(message, assetId, feeAmount, netAmount);
        receiptToken.finalizeReceipt(receiptTokenId);
        accounting.finalizeOperation(message.messageId);
    }

    function _mintInboundReceipt(
        BridgeTypes.InboundMessage calldata message,
        bytes32 assetId,
        uint256 feeAmount,
        uint256 netAmount
    ) internal returns (uint256) {
        return receiptToken.mintReceiptUnchecked(
            message.recipient,
            BridgeReceipt.ReceiptInput({
                direction: BridgeTypes.ReceiptDirection.Inbound,
                assetId: assetId,
                transferId: message.messageId,
                grossAmount: message.amount,
                netAmount: netAmount,
                feeAmount: feeAmount,
                remoteDomain: message.sourceDomain,
                remoteRecipient: message.sourceBridge
            })
        );
    }

    function _prepareOutboundContext(
        bytes32 assetId,
        bytes32 destinationDomain,
        bytes32 remoteRecipient,
        uint256 amount
    ) internal returns (OutboundContext memory ctx) {
        if (remoteRecipient == bytes32(0)) revert InvalidRecipient();
        ctx.assetId = assetId;
        ctx.destinationDomain = destinationDomain;
        ctx.remoteRecipient = remoteRecipient;
        ctx.amount = amount;

        ctx.destinationBridge = trustedRemoteBridge[destinationDomain];
        if (ctx.destinationBridge == bytes32(0)) {
            revert RemoteBridgeNotConfigured(destinationDomain);
        }

        (, bytes32 remoteAsset) = assetRegistry.validateOutbound(assetId, destinationDomain, amount);
        (uint256 feeAmount, uint256 netAmount) = feeController.quoteOutboundFee(assetId, amount);
        if (netAmount == 0) revert InvalidNetAmount();

        ctx.remoteAsset = remoteAsset;
        ctx.feeAmount = feeAmount;
        ctx.netAmount = netAmount;
        ctx.nonce = _consumeOutboundNonce(assetId);
        ctx.transferId = outboundTransferId(
            assetId,
            msg.sender,
            remoteRecipient,
            amount,
            destinationDomain,
            ctx.destinationBridge,
            remoteAsset,
            ctx.nonce
        );
        ctx.burnDay = rateLimiter.currentDay();
        ctx.burnCredit = _burnCreditApplied(assetId, amount, ctx.burnDay);
    }

    function _recordAndSettleOutbound(OutboundContext memory ctx, address sender) internal {
        outboundRouteSnapshots[ctx.transferId] = OutboundRouteSnapshot({
            remoteBridge: ctx.destinationBridge,
            remoteAsset: ctx.remoteAsset,
            burnDay: ctx.burnDay,
            burnCredit: ctx.burnCredit
        });

        rateLimiter.recordBurn(ctx.assetId, ctx.amount);
        BridgeTypes.AssetConfig memory config = assetRegistry.getAsset(ctx.assetId);
        uint256 burnedAmount =
            _settleOutboundValue(config, ctx.assetId, sender, ctx.amount, ctx.feeAmount);
        accounting.recordOutbound(
            ctx.transferId, ctx.assetId, ctx.amount, ctx.netAmount, ctx.feeAmount, burnedAmount
        );
    }

    function _mintOutboundReceipt(OutboundContext memory ctx, address owner)
        internal
        returns (uint256)
    {
        return receiptToken.mintReceipt(
            owner,
            BridgeReceipt.ReceiptInput({
                direction: BridgeTypes.ReceiptDirection.Outbound,
                assetId: ctx.assetId,
                transferId: ctx.transferId,
                grossAmount: ctx.amount,
                netAmount: ctx.netAmount,
                feeAmount: ctx.feeAmount,
                remoteDomain: ctx.destinationDomain,
                remoteRecipient: ctx.remoteRecipient
            })
        );
    }

    function _requirePendingOutbound(uint256 receiptTokenId)
        internal
        view
        returns (BridgeReceipt.ReceiptRecord memory record)
    {
        record = receiptToken.receiptOf(receiptTokenId);
        if (
            record.direction != BridgeTypes.ReceiptDirection.Outbound
                || record.status != BridgeTypes.ReceiptStatus.Pending
        ) revert InvalidReceipt(receiptTokenId);
    }

    function _routeSnapshot(bytes32 transferId)
        internal
        view
        returns (OutboundRouteSnapshot memory route)
    {
        route = outboundRouteSnapshots[transferId];
        if (route.remoteBridge == bytes32(0) || route.remoteAsset == bytes32(0)) {
            revert MissingRouteSnapshot(transferId);
        }
    }

    function _finalizationPayloadHash(
        uint256 receiptTokenId,
        BridgeReceipt.ReceiptRecord memory record,
        OutboundRouteSnapshot memory route,
        bytes32 remoteTxHash
    ) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                FINALIZATION_TYPEHASH,
                receiptTokenId,
                record.transferId,
                record.assetId,
                record.remoteDomain,
                route.remoteBridge,
                route.remoteAsset,
                record.remoteRecipient,
                record.grossAmount,
                record.netAmount,
                remoteTxHash,
                block.chainid,
                address(this)
            )
        );
    }

    function _cancellationPayloadHash(
        uint256 receiptTokenId,
        BridgeReceipt.ReceiptRecord memory record,
        OutboundRouteSnapshot memory route,
        bytes32 reasonHash
    ) internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                CANCELLATION_TYPEHASH,
                receiptTokenId,
                record.transferId,
                record.assetId,
                record.remoteDomain,
                route.remoteBridge,
                route.remoteAsset,
                record.remoteRecipient,
                record.grossAmount,
                record.netAmount,
                reasonHash,
                block.chainid,
                address(this)
            )
        );
    }

    function _burnCreditApplied(bytes32 assetId, uint256 amount, uint64 day)
        internal
        view
        returns (uint256)
    {
        DailyRateLimiter.RateLimitPolicy memory policy = rateLimiter.getPolicy(assetId);
        DailyRateLimiter.DailyBucket memory bucket = rateLimiter.getBucket(assetId, day);
        uint256 nominalCredit = amount * policy.counterflowCreditBps / BPS_DENOMINATOR;
        return nominalCredit < bucket.capacityUsed ? nominalCredit : bucket.capacityUsed;
    }

    function _settleOutboundValue(
        BridgeTypes.AssetConfig memory config,
        bytes32 assetId,
        address sender,
        uint256 amount,
        uint256 feeAmount
    ) internal returns (uint256 burnedAmount) {
        if (config.mode == BridgeTypes.AssetMode.MintBurn) {
            ArdentWrappedAsset(config.wrappedToken).burnFromBridge(sender, amount);
            return amount;
        }

        _assertReserveToken(assetId, config.localToken);
        reserveVault.lockFrom(assetId, sender, amount);
        if (feeAmount != 0) {
            reserveVault.release(assetId, feeController.treasury(), feeAmount);
        }
    }

    function _refundOutboundValue(BridgeReceipt.ReceiptRecord memory record, address recipient)
        internal
    {
        BridgeTypes.AssetConfig memory config = assetRegistry.getAsset(record.assetId);
        if (config.mode == BridgeTypes.AssetMode.MintBurn) {
            ArdentWrappedAsset wrapped = ArdentWrappedAsset(config.wrappedToken);
            wrapped.mint(recipient, record.netAmount);
            if (record.feeAmount != 0) wrapped.mint(feeController.treasury(), record.feeAmount);
            return;
        }

        _assertReserveToken(record.assetId, config.localToken);
        reserveVault.refund(record.assetId, recipient, record.netAmount);
    }

    function _assertReserveToken(bytes32 assetId, address configuredToken) internal view {
        ReserveVault.AssetReserve memory reserve = reserveVault.getReserve(assetId);
        if (reserve.token != configuredToken) {
            revert AssetEndpointMismatch(assetId, configuredToken, reserve.token);
        }
    }

    function _validateInboundMessage(BridgeTypes.InboundMessage calldata message) internal view {
        if (
            message.messageId == bytes32(0) || message.sourceDomain == bytes32(0)
                || message.sourceBridge == bytes32(0) || message.remoteAsset == bytes32(0)
                || message.amount == 0
        ) revert InvalidMessage();
        if (message.recipient == address(0)) revert InvalidRecipient();
        if (message.deadline < block.timestamp) {
            revert MessageExpired(message.deadline, block.timestamp);
        }
    }

    function _consumeOutboundNonce(bytes32 assetId) internal returns (uint64 nonce) {
        uint64 current = outboundNonces[assetId];
        if (current == type(uint64).max) revert NonceOverflow(assetId);
        unchecked {
            nonce = current + 1;
        }
        outboundNonces[assetId] = nonce;
    }
}
