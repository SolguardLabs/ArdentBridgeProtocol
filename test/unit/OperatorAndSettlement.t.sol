// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged } from "../../src/access/ProtocolAccessManager.sol";
import { OperatorRegistry } from "../../src/core/OperatorRegistry.sol";
import { SettlementVerifier } from "../../src/core/SettlementVerifier.sol";
import { BridgeTypes } from "../../src/types/BridgeTypes.sol";
import { UnitTestBase } from "./helpers/UnitTestBase.sol";

contract OperatorRegistryTest is UnitTestBase {
    OperatorRegistry internal operators;

    function setUp() public override {
        super.setUp();
        _grantToSelf(OPERATOR_ADMIN_ROLE);
        operators = new OperatorRegistry(address(access), 1 days);
    }

    function test_constructorInitializesEpochAndTimeout() public view {
        assertEq(operators.currentEpoch(), 1);
        assertEq(operators.heartbeatTimeout(), 1 days);
        assertEq(operators.totalActiveWeight(), 0);
    }

    function test_constructorRejectsExcessiveHeartbeatTimeout() public {
        uint48 invalid = 30 days + 1;
        vm.expectRevert(
            abi.encodeWithSelector(OperatorRegistry.InvalidHeartbeatTimeout.selector, invalid)
        );
        new OperatorRegistry(address(access), invalid);
    }

    function test_registerStoresInactiveOperator() public {
        operators.registerOperator(alice, 25, "ipfs://alice");
        OperatorRegistry.OperatorRecord memory record = operators.getOperator(alice);
        assertEq(record.weight, 25);
        assertEq(record.registeredAt, block.timestamp);
        assertEq(record.lastHeartbeat, block.timestamp);
        assertEq(record.metadataURI, "ipfs://alice");
        assertFalse(record.active);
        assertTrue(operators.isRegistered(alice));
        assertEq(operators.operatorCount(), 1);
        assertEq(operators.operatorAt(0), alice);
    }

    function test_registerValidatesAddressWeightMetadataAndUniqueness() public {
        vm.expectRevert(OperatorRegistry.ZeroOperator.selector);
        operators.registerOperator(address(0), 1, "");
        vm.expectRevert(OperatorRegistry.InvalidWeight.selector);
        operators.registerOperator(alice, 0, "");

        string memory oversized = new string(513);
        vm.expectRevert(abi.encodeWithSelector(OperatorRegistry.MetadataTooLong.selector, 513, 512));
        operators.registerOperator(alice, 1, oversized);

        operators.registerOperator(alice, 1, "");
        vm.expectRevert(
            abi.encodeWithSelector(OperatorRegistry.OperatorAlreadyRegistered.selector, alice)
        );
        operators.registerOperator(alice, 1, "");
    }

    function test_activationAndDeactivationMaintainWeightAndEpoch() public {
        operators.registerOperator(alice, 25, "");
        operators.activateOperator(alice);
        assertTrue(operators.isOperatorActive(alice));
        assertEq(operators.getActiveWeight(alice), 25);
        assertEq(operators.totalActiveWeight(), 25);
        assertEq(operators.currentEpoch(), 2);

        operators.deactivateOperator(alice);
        assertFalse(operators.isOperatorActive(alice));
        assertEq(operators.getActiveWeight(alice), 0);
        assertEq(operators.totalActiveWeight(), 0);
        assertEq(operators.currentEpoch(), 3);
    }

    function test_activationLifecycleRejectsInvalidTransitions() public {
        vm.expectRevert(
            abi.encodeWithSelector(OperatorRegistry.OperatorNotRegistered.selector, alice)
        );
        operators.activateOperator(alice);

        operators.registerOperator(alice, 1, "");
        vm.expectRevert(abi.encodeWithSelector(OperatorRegistry.OperatorNotActive.selector, alice));
        operators.deactivateOperator(alice);
        operators.activateOperator(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OperatorRegistry.OperatorAlreadyActive.selector, alice)
        );
        operators.activateOperator(alice);
    }

    function test_weightUpdatesAdjustActiveDenominator() public {
        operators.registerOperator(alice, 25, "");
        operators.activateOperator(alice);
        operators.setOperatorWeight(alice, 40);
        assertEq(operators.getOperator(alice).weight, 40);
        assertEq(operators.totalActiveWeight(), 40);

        vm.expectRevert(OperatorRegistry.InvalidWeight.selector);
        operators.setOperatorWeight(alice, 0);
        vm.expectRevert(OperatorRegistry.WeightUnchanged.selector);
        operators.setOperatorWeight(alice, 40);
    }

    function test_jailAndUnjailControlEligibilityWithoutChangingDenominator() public {
        operators.registerOperator(alice, 25, "");
        operators.activateOperator(alice);
        uint48 jailedUntil = uint48(block.timestamp + 2 days);
        operators.jailOperator(alice, jailedUntil, keccak256("maintenance"));
        assertTrue(operators.isOperatorJailed(alice));
        assertFalse(operators.isOperatorActive(alice));
        assertEq(operators.getActiveWeight(alice), 0);
        assertEq(operators.totalActiveWeight(), 25);

        operators.unjailOperator(alice);
        assertFalse(operators.isOperatorJailed(alice));
        assertTrue(operators.isOperatorActive(alice));
    }

    function test_jailPeriodAndUnjailStateAreValidated() public {
        operators.registerOperator(alice, 1, "");
        vm.expectPartialRevert(OperatorRegistry.InvalidJailPeriod.selector);
        operators.jailOperator(alice, uint48(block.timestamp), bytes32(0));
        vm.expectPartialRevert(OperatorRegistry.InvalidJailPeriod.selector);
        operators.jailOperator(alice, uint48(block.timestamp + 365 days + 1), bytes32(0));
        vm.expectRevert(abi.encodeWithSelector(OperatorRegistry.OperatorNotJailed.selector, alice));
        operators.unjailOperator(alice);
    }

    function test_heartbeatRestoresFreshnessBeforeTimeout() public {
        operators.registerOperator(alice, 10, "");
        operators.activateOperator(alice);
        vm.warp(block.timestamp + 1 days + 1);
        assertFalse(operators.isOperatorActive(alice));

        vm.prank(alice);
        operators.heartbeat();
        assertTrue(operators.isOperatorActive(alice));
        assertEq(operators.getOperator(alice).lastHeartbeat, block.timestamp);
    }

    function test_timeoutAndMetadataAdministration() public {
        operators.registerOperator(alice, 10, "old");
        operators.setOperatorMetadata(alice, "new");
        assertEq(operators.getOperator(alice).metadataURI, "new");

        operators.setHeartbeatTimeout(0);
        assertEq(operators.heartbeatTimeout(), 0);
        vm.expectRevert(
            abi.encodeWithSelector(OperatorRegistry.InvalidHeartbeatTimeout.selector, 0)
        );
        operators.setHeartbeatTimeout(0);
    }

    function test_operatorAdministrationIsRoleRestricted() public {
        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, OPERATOR_ADMIN_ROLE
            )
        );
        operators.registerOperator(alice, 1, "");
    }

    function test_operatorAtChecksBounds() public {
        vm.expectRevert(abi.encodeWithSelector(OperatorRegistry.IndexOutOfBounds.selector, 0, 0));
        operators.operatorAt(0);
    }
}

contract SettlementVerifierTest is UnitTestBase {
    uint256 internal constant KEY_A = 0xA11CE;
    uint256 internal constant KEY_B = 0xB0B;

    OperatorRegistry internal operators;
    SettlementVerifier internal verifier;
    address internal operatorA;
    address internal operatorB;

    function setUp() public override {
        super.setUp();
        _grantToSelf(OPERATOR_ADMIN_ROLE);
        _grantToSelf(BRIDGE_ROLE);
        operators = new OperatorRegistry(address(access), 0);
        operatorA = vm.addr(KEY_A);
        operatorB = vm.addr(KEY_B);
        operators.registerOperator(operatorA, 60, "");
        operators.registerOperator(operatorB, 40, "");
        operators.activateOperator(operatorA);
        operators.activateOperator(operatorB);
        verifier = new SettlementVerifier(address(access), address(operators), 6000, 0);
    }

    function test_constructorAndDomainConfiguration() public view {
        assertEq(address(verifier.operatorRegistry()), address(operators));
        assertEq(verifier.quorumBps(), 6000);
        assertEq(verifier.minimumQuorumWeight(), 0);
        assertEq(verifier.requiredQuorumWeight(), 60);
        assertTrue(verifier.domainSeparator() != bytes32(0));
    }

    function test_constructorValidatesRegistryAndQuorum() public {
        vm.expectRevert(SettlementVerifier.ZeroRegistry.selector);
        new SettlementVerifier(address(access), address(0), 6000, 0);
        vm.expectPartialRevert(SettlementVerifier.InvalidQuorumBps.selector);
        new SettlementVerifier(address(access), address(operators), 5000, 0);
        vm.expectPartialRevert(SettlementVerifier.InvalidQuorumBps.selector);
        new SettlementVerifier(address(access), address(operators), 10_001, 0);
    }

    function test_singleSignerMeetingQuorumVerifies() public view {
        bytes32 payload = keccak256("settlement-a");
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures =
            _single(KEY_A, operatorA, payload, epoch);
        (bytes32 digest, uint256 signedWeight, uint256 required) =
            verifier.verify(payload, epoch, signatures);
        assertEq(digest, verifier.attestationDigest(payload, epoch));
        assertEq(signedWeight, 60);
        assertEq(required, 60);
    }

    function test_twoOrderedSignaturesVerify() public view {
        bytes32 payload = keccak256("settlement-b");
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures = _bothOrdered(payload, epoch);
        (, uint256 signedWeight, uint256 required) = verifier.verify(payload, epoch, signatures);
        assertEq(signedWeight, 100);
        assertEq(required, 60);
    }

    function test_verifyAndConsumeMarksDigestAndRejectsReplay() public {
        bytes32 payload = keccak256("settlement-c");
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures =
            _single(KEY_A, operatorA, payload, epoch);
        (bytes32 digest, uint256 signedWeight) =
            verifier.verifyAndConsume(payload, epoch, signatures);
        assertEq(signedWeight, 60);
        assertTrue(verifier.consumedAttestations(digest));

        vm.expectRevert(
            abi.encodeWithSelector(SettlementVerifier.AttestationAlreadyConsumed.selector, digest)
        );
        verifier.verify(payload, epoch, signatures);
    }

    function test_verifyRejectsWrongEpochEmptyPayloadAndEmptySet() public {
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory empty = new BridgeTypes.OperatorSignature[](0);
        vm.expectRevert(SettlementVerifier.EmptyPayloadHash.selector);
        verifier.verify(bytes32(0), epoch, empty);

        bytes32 payload = keccak256("settlement-d");
        vm.expectPartialRevert(SettlementVerifier.WrongOperatorEpoch.selector);
        verifier.verify(payload, epoch - 1, empty);
        vm.expectRevert(SettlementVerifier.EmptySignatureSet.selector);
        verifier.verify(payload, epoch, empty);
    }

    function test_verifyRejectsInsufficientWeight() public {
        bytes32 payload = keccak256("settlement-e");
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures =
            _single(KEY_B, operatorB, payload, epoch);
        vm.expectRevert(
            abi.encodeWithSelector(SettlementVerifier.InsufficientWeight.selector, 40, 60)
        );
        verifier.verify(payload, epoch, signatures);
    }

    function test_verifyRejectsMismatchedSigner() public {
        bytes32 payload = keccak256("settlement-f");
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures =
            _single(KEY_A, operatorB, payload, epoch);
        vm.expectPartialRevert(SettlementVerifier.SignerMismatch.selector);
        verifier.verify(payload, epoch, signatures);
    }

    function test_verifyRequiresStrictlyIncreasingOperatorAddresses() public {
        bytes32 payload = keccak256("settlement-g");
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures = _bothOrdered(payload, epoch);
        (signatures[0], signatures[1]) = (signatures[1], signatures[0]);
        vm.expectPartialRevert(SettlementVerifier.SignaturesNotStrictlyOrdered.selector);
        verifier.verify(payload, epoch, signatures);
    }

    function test_verifyRejectsCurrentlyIneligibleOperator() public {
        operators.jailOperator(
            operatorA, uint48(block.timestamp + 1 days), keccak256("maintenance")
        );
        uint64 epoch = operators.currentEpoch();
        bytes32 payload = keccak256("settlement-h");
        BridgeTypes.OperatorSignature[] memory signatures =
            _single(KEY_A, operatorA, payload, epoch);
        vm.expectRevert(
            abi.encodeWithSelector(SettlementVerifier.InactiveOperator.selector, operatorA)
        );
        verifier.verify(payload, epoch, signatures);
    }

    function test_noActiveWeightIsRejected() public {
        OperatorRegistry emptyRegistry = new OperatorRegistry(address(access), 0);
        SettlementVerifier emptyVerifier =
            new SettlementVerifier(address(access), address(emptyRegistry), 6000, 10);
        BridgeTypes.OperatorSignature[] memory signatures = new BridgeTypes.OperatorSignature[](0);
        uint64 epoch = emptyRegistry.currentEpoch();
        vm.expectRevert(SettlementVerifier.NoActiveOperatorWeight.selector);
        emptyVerifier.verifyAndConsume(keccak256("payload"), epoch, signatures);
        assertEq(emptyVerifier.requiredQuorumWeight(), 10);
    }

    function test_governorCanUpdateQuorumConfiguration() public {
        verifier.setQuorumConfiguration(7500, 80);
        assertEq(verifier.quorumBps(), 7500);
        assertEq(verifier.minimumQuorumWeight(), 80);
        assertEq(verifier.requiredQuorumWeight(), 80);

        vm.expectRevert(SettlementVerifier.QuorumConfigurationUnchanged.selector);
        verifier.setQuorumConfiguration(7500, 80);
    }

    function test_verifyAndConsumeIsBridgeRestricted() public {
        bytes32 payload = keccak256("settlement-i");
        uint64 epoch = operators.currentEpoch();
        BridgeTypes.OperatorSignature[] memory signatures =
            _single(KEY_A, operatorA, payload, epoch);
        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, BRIDGE_ROLE
            )
        );
        verifier.verifyAndConsume(payload, epoch, signatures);
    }

    function _single(uint256 key, address declared, bytes32 payload, uint64 epoch)
        internal
        view
        returns (BridgeTypes.OperatorSignature[] memory signatures)
    {
        signatures = new BridgeTypes.OperatorSignature[](1);
        signatures[0] = BridgeTypes.OperatorSignature({
            operator: declared,
            signature: _signature(key, verifier.attestationDigest(payload, epoch))
        });
    }

    function _bothOrdered(bytes32 payload, uint64 epoch)
        internal
        view
        returns (BridgeTypes.OperatorSignature[] memory signatures)
    {
        bytes32 digest = verifier.attestationDigest(payload, epoch);
        BridgeTypes.OperatorSignature memory first = BridgeTypes.OperatorSignature({
            operator: operatorA, signature: _signature(KEY_A, digest)
        });
        BridgeTypes.OperatorSignature memory second = BridgeTypes.OperatorSignature({
            operator: operatorB, signature: _signature(KEY_B, digest)
        });
        if (first.operator > second.operator) (first, second) = (second, first);
        signatures = new BridgeTypes.OperatorSignature[](2);
        signatures[0] = first;
        signatures[1] = second;
    }

    function _signature(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }
}
