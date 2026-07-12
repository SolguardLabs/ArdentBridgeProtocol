// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";

import { ProtocolAccessManager } from "../../src/access/ProtocolAccessManager.sol";
import { ArdentBridge } from "../../src/ArdentBridge.sol";
import { AssetRegistry } from "../../src/core/AssetRegistry.sol";
import { BridgeAccounting } from "../../src/core/BridgeAccounting.sol";
import { BridgeReceipt } from "../../src/core/BridgeReceipt.sol";
import { DailyRateLimiter } from "../../src/core/DailyRateLimiter.sol";
import { FeeController } from "../../src/core/FeeController.sol";
import { OperatorRegistry } from "../../src/core/OperatorRegistry.sol";
import { ReserveVault } from "../../src/core/ReserveVault.sol";
import { SettlementVerifier } from "../../src/core/SettlementVerifier.sol";
import { ArdentWrappedAsset } from "../../src/tokens/ArdentWrappedAsset.sol";
import { WrappedAssetFactory } from "../../src/tokens/WrappedAssetFactory.sol";
import { BridgeTypes } from "../../src/types/BridgeTypes.sol";

contract MockBridgeERC20 {
    string public name;
    string public symbol;
    uint8 public immutable decimals;
    uint256 public totalSupply;

    mapping(address account => uint256 balance) public balanceOf;
    mapping(address owner => mapping(address spender => uint256 amount)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 amount);
    event Approval(address indexed owner, address indexed spender, uint256 amount);

    constructor(string memory name_, string memory symbol_, uint8 decimals_) {
        name = name_;
        symbol = symbol_;
        decimals = decimals_;
    }

    function mint(address recipient, uint256 amount) external {
        require(recipient != address(0), "ZERO_RECIPIENT");
        totalSupply += amount;
        balanceOf[recipient] += amount;
        emit Transfer(address(0), recipient, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address recipient, uint256 amount) external returns (bool) {
        _transfer(msg.sender, recipient, amount);
        return true;
    }

    function transferFrom(address owner, address recipient, uint256 amount)
        external
        returns (bool)
    {
        uint256 currentAllowance = allowance[owner][msg.sender];
        require(currentAllowance >= amount, "INSUFFICIENT_ALLOWANCE");
        if (currentAllowance != type(uint256).max) {
            allowance[owner][msg.sender] = currentAllowance - amount;
            emit Approval(owner, msg.sender, currentAllowance - amount);
        }
        _transfer(owner, recipient, amount);
        return true;
    }

    function _transfer(address sender, address recipient, uint256 amount) internal {
        require(recipient != address(0), "ZERO_RECIPIENT");
        uint256 currentBalance = balanceOf[sender];
        require(currentBalance >= amount, "INSUFFICIENT_BALANCE");
        balanceOf[sender] = currentBalance - amount;
        balanceOf[recipient] += amount;
        emit Transfer(sender, recipient, amount);
    }
}

abstract contract ArdentBridgeIntegrationFixture is Test {
    bytes32 internal constant ASSET_ADMIN_ROLE = keccak256("ASSET_ADMIN_ROLE");
    bytes32 internal constant OPERATOR_ADMIN_ROLE = keccak256("OPERATOR_ADMIN_ROLE");
    bytes32 internal constant GUARDIAN_ROLE = keccak256("GUARDIAN_ROLE");
    bytes32 internal constant TREASURY_ROLE = keccak256("TREASURY_ROLE");
    bytes32 internal constant BRIDGE_ROLE = keccak256("BRIDGE_ROLE");

    bytes32 internal constant MINT_BURN_ASSET_ID = keccak256("ARDENT_WRAPPED_USDC");
    bytes32 internal constant LOCK_RELEASE_ASSET_ID = keccak256("ARDENT_CANONICAL_DAI");
    bytes32 internal constant MINT_BURN_DOMAIN = keccak256("ethereum-mainnet");
    bytes32 internal constant LOCK_RELEASE_DOMAIN = keccak256("arbitrum-one");
    bytes32 internal constant MINT_BURN_REMOTE_ASSET = keccak256("ethereum-usdc");
    bytes32 internal constant LOCK_RELEASE_REMOTE_ASSET = keccak256("arbitrum-dai");
    bytes32 internal constant MINT_BURN_REMOTE_BRIDGE = keccak256("ethereum-ardent-bridge");
    bytes32 internal constant LOCK_RELEASE_REMOTE_BRIDGE = keccak256("arbitrum-ardent-bridge");

    uint128 internal constant MIN_TRANSFER = 1 ether;
    uint128 internal constant MAX_TRANSFER = 1_000_000 ether;
    uint128 internal constant DAILY_LIMIT = 2_000_000 ether;

    uint256 internal constant OPERATOR_ONE_KEY = 0xA11CE;
    uint256 internal constant OPERATOR_TWO_KEY = 0xB0B;
    uint256 internal constant OPERATOR_THREE_KEY = 0xC0FFEE;

    ProtocolAccessManager internal accessManager;
    AssetRegistry internal assetRegistry;
    DailyRateLimiter internal rateLimiter;
    FeeController internal feeController;
    OperatorRegistry internal operatorRegistry;
    SettlementVerifier internal verifier;
    BridgeReceipt internal receipt;
    ReserveVault internal reserveVault;
    BridgeAccounting internal accounting;
    WrappedAssetFactory internal wrappedFactory;
    ArdentWrappedAsset internal wrappedAsset;
    MockBridgeERC20 internal canonicalToken;
    ArdentBridge internal bridge;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal treasury = makeAddr("treasury");
    address internal relayer = makeAddr("relayer");

    uint256[3] internal operatorKeys;
    address[3] internal operators;

    function setUp() public virtual {
        vm.warp(1_800_000_000);

        accessManager = new ProtocolAccessManager(address(this));
        accessManager.grantRole(ASSET_ADMIN_ROLE, address(this));
        accessManager.grantRole(OPERATOR_ADMIN_ROLE, address(this));
        accessManager.grantRole(GUARDIAN_ROLE, address(this));
        accessManager.grantRole(TREASURY_ROLE, address(this));

        operatorRegistry = new OperatorRegistry(address(accessManager), 0);
        _configureOperators();
        verifier =
            new SettlementVerifier(address(accessManager), address(operatorRegistry), 6700, 0);

        assetRegistry = new AssetRegistry(address(accessManager));
        rateLimiter = new DailyRateLimiter(address(accessManager));
        feeController = new FeeController(address(accessManager), treasury);
        receipt = new BridgeReceipt(
            address(accessManager), "Ardent Bridge Receipt", "ABR", "ipfs://ardent/receipts/"
        );
        reserveVault = new ReserveVault(address(accessManager));
        accounting = new BridgeAccounting(address(accessManager));
        wrappedFactory = new WrappedAssetFactory(address(accessManager));
        canonicalToken = new MockBridgeERC20("Canonical DAI", "cDAI", 18);

        wrappedAsset = ArdentWrappedAsset(
            wrappedFactory.deployWrappedAsset(
                MINT_BURN_ASSET_ID, "Ardent Wrapped USDC", "awUSDC", 18
            )
        );

        _configureAssets();

        bridge = new ArdentBridge(
            address(accessManager),
            address(assetRegistry),
            address(rateLimiter),
            address(feeController),
            address(verifier),
            address(receipt),
            address(reserveVault),
            address(accounting)
        );
        accessManager.grantRole(BRIDGE_ROLE, address(bridge));

        bridge.setRemoteBridge(MINT_BURN_DOMAIN, MINT_BURN_REMOTE_BRIDGE);
        bridge.setRemoteBridge(LOCK_RELEASE_DOMAIN, LOCK_RELEASE_REMOTE_BRIDGE);

        vm.label(address(bridge), "ArdentBridge");
        vm.label(address(wrappedAsset), "ArdentWrappedAsset");
        vm.label(address(canonicalToken), "CanonicalToken");
        vm.label(address(reserveVault), "ReserveVault");
    }

    function _configureOperators() internal {
        operatorKeys[0] = OPERATOR_ONE_KEY;
        operatorKeys[1] = OPERATOR_TWO_KEY;
        operatorKeys[2] = OPERATOR_THREE_KEY;
        operators[0] = vm.addr(OPERATOR_ONE_KEY);
        operators[1] = vm.addr(OPERATOR_TWO_KEY);
        operators[2] = vm.addr(OPERATOR_THREE_KEY);

        operatorRegistry.registerOperator(operators[0], 40, "https://operators.ardent/one");
        operatorRegistry.registerOperator(operators[1], 35, "https://operators.ardent/two");
        operatorRegistry.registerOperator(operators[2], 25, "https://operators.ardent/three");
        operatorRegistry.activateOperator(operators[0]);
        operatorRegistry.activateOperator(operators[1]);
        operatorRegistry.activateOperator(operators[2]);
    }

    function _configureAssets() internal {
        assetRegistry.registerAsset(
            MINT_BURN_ASSET_ID,
            BridgeTypes.AssetConfig({
                localToken: address(0),
                wrappedToken: address(wrappedAsset),
                originDomain: MINT_BURN_DOMAIN,
                remoteAsset: MINT_BURN_REMOTE_ASSET,
                decimals: 18,
                minTransfer: MIN_TRANSFER,
                maxTransfer: MAX_TRANSFER,
                mode: BridgeTypes.AssetMode.MintBurn,
                inboundEnabled: true,
                outboundEnabled: true
            })
        );
        assetRegistry.registerAsset(
            LOCK_RELEASE_ASSET_ID,
            BridgeTypes.AssetConfig({
                localToken: address(canonicalToken),
                wrappedToken: address(0),
                originDomain: LOCK_RELEASE_DOMAIN,
                remoteAsset: LOCK_RELEASE_REMOTE_ASSET,
                decimals: 18,
                minTransfer: MIN_TRANSFER,
                maxTransfer: MAX_TRANSFER,
                mode: BridgeTypes.AssetMode.LockRelease,
                inboundEnabled: true,
                outboundEnabled: true
            })
        );

        rateLimiter.configurePolicy(MINT_BURN_ASSET_ID, DAILY_LIMIT, DAILY_LIMIT, 5000);
        rateLimiter.configurePolicy(LOCK_RELEASE_ASSET_ID, DAILY_LIMIT, DAILY_LIMIT, 5000);
        feeController.setFeeSchedule(MINT_BURN_ASSET_ID, 100, 50, 0, 0);
        feeController.setFeeSchedule(LOCK_RELEASE_ASSET_ID, 100, 50, 0, 0);
        reserveVault.registerAsset(LOCK_RELEASE_ASSET_ID, address(canonicalToken));
    }

    function _newInbound(bytes32 assetId, address recipient, uint256 amount, bytes32 salt)
        internal
        view
        returns (BridgeTypes.InboundMessage memory message)
    {
        bool isMintBurn = assetId == MINT_BURN_ASSET_ID;
        bytes32 sourceDomain = isMintBurn ? MINT_BURN_DOMAIN : LOCK_RELEASE_DOMAIN;
        bytes32 sourceBridge = isMintBurn ? MINT_BURN_REMOTE_BRIDGE : LOCK_RELEASE_REMOTE_BRIDGE;
        bytes32 remoteAsset = isMintBurn ? MINT_BURN_REMOTE_ASSET : LOCK_RELEASE_REMOTE_ASSET;

        message = BridgeTypes.InboundMessage({
            messageId: keccak256(abi.encode("inbound", assetId, recipient, amount, salt)),
            sourceDomain: sourceDomain,
            sourceBridge: sourceBridge,
            remoteAsset: remoteAsset,
            recipient: recipient,
            amount: amount,
            nonce: uint64(uint256(keccak256(abi.encode(salt, recipient)))),
            deadline: uint48(block.timestamp + 1 days)
        });
    }

    function _signPayload(bytes32 payloadHash, uint64 epoch, uint256 signerCount)
        internal
        view
        returns (BridgeTypes.OperatorSignature[] memory signatures)
    {
        require(signerCount != 0 && signerCount <= operatorKeys.length, "INVALID_SIGNER_COUNT");
        bytes32 digest = verifier.attestationDigest(payloadHash, epoch);
        signatures = new BridgeTypes.OperatorSignature[](signerCount);

        for (uint256 i; i < signerCount; ++i) {
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(operatorKeys[i], digest);
            signatures[i] = BridgeTypes.OperatorSignature({
                operator: operators[i], signature: abi.encodePacked(r, s, v)
            });
        }

        for (uint256 i = 1; i < signerCount; ++i) {
            BridgeTypes.OperatorSignature memory candidate = signatures[i];
            uint256 cursor = i;
            while (cursor != 0 && signatures[cursor - 1].operator > candidate.operator) {
                signatures[cursor] = signatures[cursor - 1];
                --cursor;
            }
            signatures[cursor] = candidate;
        }
    }

    function _signInbound(
        BridgeTypes.InboundMessage memory message,
        bytes32 assetId,
        uint256 signerCount
    ) internal view returns (uint64 epoch, BridgeTypes.OperatorSignature[] memory signatures) {
        epoch = operatorRegistry.currentEpoch();
        bytes32 payloadHash = bridge.inboundPayloadHash(message, assetId);
        signatures = _signPayload(payloadHash, epoch, signerCount);
    }

    function _settleMintBurnInbound(address recipient, uint256 amount, bytes32 salt)
        internal
        returns (uint256 receiptTokenId, BridgeTypes.InboundMessage memory message)
    {
        message = _newInbound(MINT_BURN_ASSET_ID, recipient, amount, salt);
        (uint64 epoch, BridgeTypes.OperatorSignature[] memory signatures) =
            _signInbound(message, MINT_BURN_ASSET_ID, 3);
        receiptTokenId = bridge.submitInbound(message, epoch, signatures);
    }

    function _finalizeOutbound(uint256 receiptTokenId, bytes32 remoteTxHash) internal {
        BridgeReceipt.ReceiptRecord memory record = receipt.receiptOf(receiptTokenId);
        bytes32 payloadHash = bridge.finalizationPayloadHash(receiptTokenId, record, remoteTxHash);
        uint64 epoch = operatorRegistry.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures = _signPayload(payloadHash, epoch, 3);
        vm.prank(relayer);
        bridge.finalizeOutbound(receiptTokenId, remoteTxHash, epoch, signatures);
    }

    function _cancelOutbound(uint256 receiptTokenId, bytes32 reasonHash) internal {
        BridgeReceipt.ReceiptRecord memory record = receipt.receiptOf(receiptTokenId);
        bytes32 payloadHash = bridge.cancellationPayloadHash(receiptTokenId, record, reasonHash);
        uint64 epoch = operatorRegistry.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures = _signPayload(payloadHash, epoch, 3);
        vm.prank(relayer);
        bridge.cancelOutbound(receiptTokenId, reasonHash, epoch, signatures);
    }
}

contract ArdentBridgeIntegrationTest is ArdentBridgeIntegrationFixture {
    function test_InboundMintBurn_SettlesFeesReceiptAndAccounting() public {
        uint256 amount = 10_000 ether;
        BridgeTypes.InboundMessage memory message =
            _newInbound(MINT_BURN_ASSET_ID, alice, amount, keccak256("inbound-economics"));
        (uint256 expectedFee, uint256 expectedNet) =
            feeController.quoteInboundFee(MINT_BURN_ASSET_ID, amount);
        (uint64 epoch, BridgeTypes.OperatorSignature[] memory signatures) =
            _signInbound(message, MINT_BURN_ASSET_ID, 3);

        assertLt(uint160(signatures[0].operator), uint160(signatures[1].operator));
        assertLt(uint160(signatures[1].operator), uint160(signatures[2].operator));

        bytes32 payloadHash = bridge.inboundPayloadHash(message, MINT_BURN_ASSET_ID);
        bytes32 digest = verifier.attestationDigest(payloadHash, epoch);
        uint256 receiptTokenId = bridge.submitInbound(message, epoch, signatures);

        assertEq(wrappedAsset.balanceOf(alice), expectedNet);
        assertEq(wrappedAsset.balanceOf(treasury), expectedFee);
        assertEq(wrappedAsset.totalSupply(), amount);
        assertTrue(bridge.processedInboundMessages(message.messageId));
        assertTrue(verifier.consumedAttestations(digest));

        assertEq(receipt.ownerOf(receiptTokenId), alice);
        assertEq(receipt.tokenIdByTransferId(message.messageId), receiptTokenId);
        BridgeReceipt.ReceiptRecord memory receiptRecord = receipt.receiptOf(receiptTokenId);
        assertEq(uint256(receiptRecord.direction), uint256(BridgeTypes.ReceiptDirection.Inbound));
        assertEq(uint256(receiptRecord.status), uint256(BridgeTypes.ReceiptStatus.Finalized));
        assertEq(receiptRecord.assetId, MINT_BURN_ASSET_ID);
        assertEq(receiptRecord.transferId, message.messageId);
        assertEq(receiptRecord.grossAmount, amount);
        assertEq(receiptRecord.netAmount, expectedNet);
        assertEq(receiptRecord.feeAmount, expectedFee);

        BridgeAccounting.OperationRecord memory operation =
            accounting.getOperation(message.messageId);
        assertEq(uint256(operation.direction), uint256(BridgeAccounting.Direction.Inbound));
        assertEq(uint256(operation.status), uint256(BridgeAccounting.OperationStatus.Finalized));
        assertEq(operation.grossAmount, amount);
        assertEq(operation.netAmount, expectedNet);
        assertEq(operation.feeAmount, expectedFee);
        assertEq(operation.mintedAmount, amount);
        assertEq(operation.burnedAmount, 0);

        BridgeAccounting.AssetTotals memory totals = accounting.getAssetTotals(MINT_BURN_ASSET_ID);
        assertEq(totals.grossAmount, amount);
        assertEq(totals.netAmount, expectedNet);
        assertEq(totals.feeAmount, expectedFee);
        assertEq(totals.mintedAmount, amount);
        assertEq(totals.pendingAmount, 0);
        assertEq(totals.finalizedAmount, amount);
        assertEq(totals.operationCount, 1);
        assertEq(totals.finalizedOperations, 1);
    }

    function test_OutboundMintBurn_InitiatesAndFinalizes() public {
        uint256 inboundAmount = 10_000 ether;
        _settleMintBurnInbound(alice, inboundAmount, keccak256("outbound-funding"));

        uint256 outboundAmount = 4000 ether;
        (uint256 expectedFee, uint256 expectedNet) =
            feeController.quoteOutboundFee(MINT_BURN_ASSET_ID, outboundAmount);
        uint256 balanceBefore = wrappedAsset.balanceOf(alice);
        uint256 supplyBefore = wrappedAsset.totalSupply();
        bytes32 remoteRecipient = bytes32(uint256(uint160(bob)));

        vm.prank(alice);
        (uint256 receiptTokenId, bytes32 transferId) = bridge.initiateOutbound(
            MINT_BURN_ASSET_ID, MINT_BURN_DOMAIN, remoteRecipient, outboundAmount
        );

        assertEq(wrappedAsset.balanceOf(alice), balanceBefore - outboundAmount);
        assertEq(wrappedAsset.totalSupply(), supplyBefore - outboundAmount);
        assertEq(receipt.ownerOf(receiptTokenId), alice);

        BridgeReceipt.ReceiptRecord memory record = receipt.receiptOf(receiptTokenId);
        assertEq(uint256(record.direction), uint256(BridgeTypes.ReceiptDirection.Outbound));
        assertEq(uint256(record.status), uint256(BridgeTypes.ReceiptStatus.Pending));
        assertEq(record.transferId, transferId);
        assertEq(record.grossAmount, outboundAmount);
        assertEq(record.netAmount, expectedNet);
        assertEq(record.feeAmount, expectedFee);
        assertEq(record.remoteDomain, MINT_BURN_DOMAIN);
        assertEq(record.remoteRecipient, remoteRecipient);

        BridgeAccounting.OperationRecord memory pending = accounting.getOperation(transferId);
        assertEq(uint256(pending.direction), uint256(BridgeAccounting.Direction.Outbound));
        assertEq(uint256(pending.status), uint256(BridgeAccounting.OperationStatus.Pending));
        assertEq(pending.burnedAmount, outboundAmount);

        bytes32 remoteTxHash = keccak256("remote-outbound-execution");
        bytes32 payloadHash = bridge.finalizationPayloadHash(receiptTokenId, record, remoteTxHash);
        uint64 epoch = operatorRegistry.currentEpoch();
        bytes32 digest = verifier.attestationDigest(payloadHash, epoch);
        BridgeTypes.OperatorSignature[] memory signatures = _signPayload(payloadHash, epoch, 3);

        vm.prank(relayer);
        bridge.finalizeOutbound(receiptTokenId, remoteTxHash, epoch, signatures);

        bytes32 executionKey =
            bridge.remoteExecutionKey(MINT_BURN_DOMAIN, MINT_BURN_REMOTE_BRIDGE, remoteTxHash);
        assertTrue(bridge.processedRemoteExecutions(executionKey));
        assertTrue(verifier.consumedAttestations(digest));
        assertEq(
            uint256(receipt.receiptOf(receiptTokenId).status),
            uint256(BridgeTypes.ReceiptStatus.Finalized)
        );
        assertEq(
            uint256(accounting.getOperation(transferId).status),
            uint256(BridgeAccounting.OperationStatus.Finalized)
        );
    }

    function test_InboundMessageCannotBeSubmittedTwice() public {
        BridgeTypes.InboundMessage memory message =
            _newInbound(MINT_BURN_ASSET_ID, alice, 100 ether, keccak256("message-replay"));
        (uint64 epoch, BridgeTypes.OperatorSignature[] memory signatures) =
            _signInbound(message, MINT_BURN_ASSET_ID, 3);

        bridge.submitInbound(message, epoch, signatures);

        vm.expectRevert(
            abi.encodeWithSelector(ArdentBridge.MessageAlreadyProcessed.selector, message.messageId)
        );
        bridge.submitInbound(message, epoch, signatures);
    }

    function test_RemoteExecutionHashCannotFinalizeTwice() public {
        _settleMintBurnInbound(alice, 5000 ether, keccak256("remote-hash-funding"));
        vm.prank(alice);
        (uint256 receiptTokenId,) = bridge.initiateOutbound(
            MINT_BURN_ASSET_ID, MINT_BURN_DOMAIN, bytes32(uint256(uint160(bob))), 1000 ether
        );

        bytes32 remoteTxHash = keccak256("unique-remote-transaction");
        _finalizeOutbound(receiptTokenId, remoteTxHash);

        vm.prank(alice);
        (uint256 secondReceiptTokenId,) = bridge.initiateOutbound(
            MINT_BURN_ASSET_ID, MINT_BURN_DOMAIN, bytes32(uint256(uint160(bob))), 1000 ether
        );

        BridgeTypes.OperatorSignature[] memory noSignatures = new BridgeTypes.OperatorSignature[](0);
        uint64 epoch = operatorRegistry.currentEpoch();
        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentBridge.RemoteExecutionAlreadyProcessed.selector, remoteTxHash
            )
        );
        bridge.finalizeOutbound(secondReceiptTokenId, remoteTxHash, epoch, noSignatures);
    }

    function test_OutboundCancellationRefundsMintBurnAndRestoresAccounting() public {
        uint256 inboundAmount = 5000 ether;
        _settleMintBurnInbound(alice, inboundAmount, keccak256("cancel-funding"));

        uint256 outboundAmount = 1000 ether;
        (uint256 expectedFee, uint256 expectedNet) =
            feeController.quoteOutboundFee(MINT_BURN_ASSET_ID, outboundAmount);
        uint256 aliceBefore = wrappedAsset.balanceOf(alice);
        uint256 treasuryBefore = wrappedAsset.balanceOf(treasury);
        uint256 supplyBefore = wrappedAsset.totalSupply();

        vm.prank(alice);
        (uint256 receiptTokenId, bytes32 transferId) = bridge.initiateOutbound(
            MINT_BURN_ASSET_ID, MINT_BURN_DOMAIN, bytes32(uint256(uint160(bob))), outboundAmount
        );

        _cancelOutbound(receiptTokenId, keccak256("remote-execution-cancelled"));

        assertEq(wrappedAsset.balanceOf(alice), aliceBefore - outboundAmount + expectedNet);
        assertEq(wrappedAsset.balanceOf(treasury), treasuryBefore + expectedFee);
        assertEq(wrappedAsset.totalSupply(), supplyBefore);

        assertEq(
            uint256(receipt.receiptOf(receiptTokenId).status),
            uint256(BridgeTypes.ReceiptStatus.Cancelled)
        );
        assertEq(
            uint256(accounting.getOperation(transferId).status),
            uint256(BridgeAccounting.OperationStatus.Cancelled)
        );

        DailyRateLimiter.DailyBucket memory bucket =
            rateLimiter.getBucket(MINT_BURN_ASSET_ID, rateLimiter.currentDay());
        assertEq(bucket.grossBurned, 0);
        assertEq(bucket.capacityUsed, inboundAmount);
    }

    function test_InboundRequiresSufficientOperatorQuorum() public {
        BridgeTypes.InboundMessage memory message =
            _newInbound(MINT_BURN_ASSET_ID, alice, 100 ether, keccak256("quorum"));
        (uint64 epoch, BridgeTypes.OperatorSignature[] memory signatures) =
            _signInbound(message, MINT_BURN_ASSET_ID, 1);
        uint256 signedWeight = operatorRegistry.getActiveWeight(operators[0]);
        uint256 requiredWeight = verifier.requiredQuorumWeight();

        vm.expectRevert(
            abi.encodeWithSelector(
                SettlementVerifier.InsufficientWeight.selector, signedWeight, requiredWeight
            )
        );
        bridge.submitInbound(message, epoch, signatures);
    }

    function test_InboundValidatesExpirationAndRemoteBridge() public {
        BridgeTypes.OperatorSignature[] memory noSignatures = new BridgeTypes.OperatorSignature[](0);
        uint64 epoch = operatorRegistry.currentEpoch();
        BridgeTypes.InboundMessage memory expired =
            _newInbound(MINT_BURN_ASSET_ID, alice, 100 ether, keccak256("expired"));
        expired.deadline = uint48(block.timestamp - 1);

        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentBridge.MessageExpired.selector, expired.deadline, block.timestamp
            )
        );
        bridge.submitInbound(expired, epoch, noSignatures);

        BridgeTypes.InboundMessage memory untrusted =
            _newInbound(MINT_BURN_ASSET_ID, alice, 100 ether, keccak256("untrusted"));
        bytes32 suppliedBridge = keccak256("different-remote-bridge");
        untrusted.sourceBridge = suppliedBridge;
        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentBridge.UntrustedRemoteBridge.selector,
                MINT_BURN_DOMAIN,
                suppliedBridge,
                MINT_BURN_REMOTE_BRIDGE
            )
        );
        bridge.submitInbound(untrusted, epoch, noSignatures);

        BridgeTypes.InboundMessage memory unknown =
            _newInbound(MINT_BURN_ASSET_ID, alice, 100 ether, keccak256("unknown-domain"));
        bytes32 unknownDomain = keccak256("unknown-domain");
        unknown.sourceDomain = unknownDomain;
        unknown.sourceBridge = keccak256("unknown-bridge");
        vm.expectRevert(
            abi.encodeWithSelector(ArdentBridge.RemoteBridgeNotConfigured.selector, unknownDomain)
        );
        bridge.submitInbound(unknown, epoch, noSignatures);
    }

    function test_DirectionalPausesStopAndResumeSettlement() public {
        BridgeTypes.InboundMessage memory message =
            _newInbound(MINT_BURN_ASSET_ID, alice, 100 ether, keccak256("paused-inbound"));
        BridgeTypes.OperatorSignature[] memory noSignatures = new BridgeTypes.OperatorSignature[](0);
        uint64 epoch = operatorRegistry.currentEpoch();

        bridge.pauseInbound();
        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentBridge.DirectionPaused.selector, BridgeTypes.ReceiptDirection.Inbound
            )
        );
        bridge.submitInbound(message, epoch, noSignatures);
        bridge.unpauseInbound();
        assertFalse(bridge.inboundPaused());

        bridge.pauseOutbound();
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentBridge.DirectionPaused.selector, BridgeTypes.ReceiptDirection.Outbound
            )
        );
        bridge.initiateOutbound(
            MINT_BURN_ASSET_ID, MINT_BURN_DOMAIN, bytes32(uint256(uint160(bob))), 100 ether
        );
        bridge.unpauseOutbound();
        assertFalse(bridge.outboundPaused());
    }

    function test_LockReleaseRoute_CustodiesAndReleasesCanonicalToken() public {
        uint256 initialBalance = 1000 ether;
        uint256 outboundAmount = 600 ether;
        uint256 inboundAmount = 200 ether;
        canonicalToken.mint(alice, initialBalance);

        vm.prank(alice);
        canonicalToken.approve(address(reserveVault), type(uint256).max);
        (uint256 outboundFee, uint256 outboundNet) =
            feeController.quoteOutboundFee(LOCK_RELEASE_ASSET_ID, outboundAmount);

        vm.prank(alice);
        (uint256 outboundReceiptId, bytes32 outboundTransferId) = bridge.initiateOutbound(
            LOCK_RELEASE_ASSET_ID,
            LOCK_RELEASE_DOMAIN,
            bytes32(uint256(uint160(bob))),
            outboundAmount
        );

        ReserveVault.AssetReserve memory afterLock = reserveVault.getReserve(LOCK_RELEASE_ASSET_ID);
        assertEq(canonicalToken.balanceOf(alice), initialBalance - outboundAmount);
        assertEq(canonicalToken.balanceOf(treasury), outboundFee);
        assertEq(canonicalToken.balanceOf(address(reserveVault)), outboundNet);
        assertEq(afterLock.lockedBalance, outboundNet);
        assertEq(afterLock.cumulativeLocked, outboundAmount);
        assertEq(afterLock.cumulativeReleased, outboundFee);
        assertEq(accounting.getOperation(outboundTransferId).burnedAmount, 0);

        BridgeTypes.InboundMessage memory inbound = _newInbound(
            LOCK_RELEASE_ASSET_ID, bob, inboundAmount, keccak256("canonical-release")
        );
        (uint256 inboundFee, uint256 inboundNet) =
            feeController.quoteInboundFee(LOCK_RELEASE_ASSET_ID, inboundAmount);
        (uint64 epoch, BridgeTypes.OperatorSignature[] memory signatures) =
            _signInbound(inbound, LOCK_RELEASE_ASSET_ID, 3);
        uint256 inboundReceiptId = bridge.submitInbound(inbound, epoch, signatures);

        ReserveVault.AssetReserve memory afterRelease =
            reserveVault.getReserve(LOCK_RELEASE_ASSET_ID);
        assertEq(canonicalToken.balanceOf(bob), inboundNet);
        assertEq(canonicalToken.balanceOf(treasury), outboundFee + inboundFee);
        assertEq(canonicalToken.balanceOf(address(reserveVault)), outboundNet - inboundAmount);
        assertEq(afterRelease.lockedBalance, outboundNet - inboundAmount);
        assertEq(afterRelease.cumulativeReleased, outboundFee + inboundAmount);
        assertEq(
            uint256(receipt.receiptOf(inboundReceiptId).status),
            uint256(BridgeTypes.ReceiptStatus.Finalized)
        );
        assertEq(accounting.getOperation(inbound.messageId).mintedAmount, 0);

        bytes32 remoteTxHash = keccak256("canonical-remote-execution");
        _finalizeOutbound(outboundReceiptId, remoteTxHash);
        assertEq(
            uint256(receipt.receiptOf(outboundReceiptId).status),
            uint256(BridgeTypes.ReceiptStatus.Finalized)
        );
        assertEq(
            uint256(accounting.getOperation(outboundTransferId).status),
            uint256(BridgeAccounting.OperationStatus.Finalized)
        );
    }

    function testFuzz_InboundMintBurn_SettlesBoundedAmounts(uint128 rawAmount) public {
        uint256 amount = bound(uint256(rawAmount), MIN_TRANSFER, 100_000 ether);
        BridgeTypes.InboundMessage memory message = _newInbound(
            MINT_BURN_ASSET_ID, alice, amount, keccak256(abi.encode("fuzz-inbound", rawAmount))
        );
        (uint256 expectedFee, uint256 expectedNet) =
            feeController.quoteInboundFee(MINT_BURN_ASSET_ID, amount);
        (uint64 epoch, BridgeTypes.OperatorSignature[] memory signatures) =
            _signInbound(message, MINT_BURN_ASSET_ID, 3);

        uint256 receiptTokenId = bridge.submitInbound(message, epoch, signatures);

        assertEq(wrappedAsset.balanceOf(alice), expectedNet);
        assertEq(wrappedAsset.balanceOf(treasury), expectedFee);
        assertEq(wrappedAsset.totalSupply(), amount);
        assertEq(receipt.ownerOf(receiptTokenId), alice);
        assertEq(accounting.getOperation(message.messageId).grossAmount, amount);
        assertEq(
            uint256(accounting.getOperation(message.messageId).status),
            uint256(BridgeAccounting.OperationStatus.Finalized)
        );
    }
}
