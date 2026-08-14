// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { ArdentBridge } from "../../src/ArdentBridge.sol";
import { AccessManaged } from "../../src/access/ProtocolAccessManager.sol";
import { AssetRegistry } from "../../src/core/AssetRegistry.sol";
import { BridgeAccounting } from "../../src/core/BridgeAccounting.sol";
import { BridgeReceipt } from "../../src/core/BridgeReceipt.sol";
import { DailyRateLimiter } from "../../src/core/DailyRateLimiter.sol";
import { FeeController } from "../../src/core/FeeController.sol";
import { OperatorRegistry } from "../../src/core/OperatorRegistry.sol";
import { ReserveVault } from "../../src/core/ReserveVault.sol";
import { SettlementVerifier } from "../../src/core/SettlementVerifier.sol";
import { BridgeGovernanceTimelock } from "../../src/governance/BridgeGovernanceTimelock.sol";
import { BridgeCheckpointRegistry } from "../../src/monitoring/BridgeCheckpointRegistry.sol";
import { BridgeTypes } from "../../src/types/BridgeTypes.sol";
import { UnitTestBase } from "../unit/helpers/UnitTestBase.sol";

contract OperationalGovernanceTest is UnitTestBase {
    bytes32 internal constant ASSET_ID = keccak256("ARDENT_USD");
    bytes32 internal constant REMOTE_DOMAIN = keccak256("DOMAIN_B");
    bytes32 internal constant REMOTE_ASSET = keccak256("REMOTE_USD");

    DailyRateLimiter internal limiter;
    BridgeCheckpointRegistry internal checkpoints;
    BridgeGovernanceTimelock internal timelock;

    function setUp() public override {
        super.setUp();
        _grantToSelf(ASSET_ADMIN_ROLE);
        _grantToSelf(BRIDGE_ROLE);
        _grantToSelf(GUARDIAN_ROLE);
        _grantToSelf(KEEPER_ROLE);

        AssetRegistry registry = new AssetRegistry(address(access));
        limiter = new DailyRateLimiter(address(access));
        FeeController fees = new FeeController(address(access), treasury);
        OperatorRegistry operators = new OperatorRegistry(address(access), 1 days);
        SettlementVerifier verifier =
            new SettlementVerifier(address(access), address(operators), 6670, 1);
        BridgeReceipt receipts =
            new BridgeReceipt(address(access), "Ardent Receipt", "ABR", "ipfs://ardent/");
        ReserveVault reserves = new ReserveVault(address(access));
        BridgeAccounting accounting = new BridgeAccounting(address(access));
        ArdentBridge bridge = new ArdentBridge(
            address(access),
            address(registry),
            address(limiter),
            address(fees),
            address(verifier),
            address(receipts),
            address(reserves),
            address(accounting)
        );

        registry.registerAsset(
            ASSET_ID,
            BridgeTypes.AssetConfig({
                localToken: address(0),
                wrappedToken: address(0xBEEF),
                originDomain: REMOTE_DOMAIN,
                remoteAsset: REMOTE_ASSET,
                decimals: 18,
                minTransfer: 1,
                maxTransfer: type(uint128).max,
                mode: BridgeTypes.AssetMode.MintBurn,
                inboundEnabled: true,
                outboundEnabled: true
            })
        );
        limiter.configurePolicy(ASSET_ID, 1000 ether, 1000 ether, 5000);
        bridge.setRemoteBridge(REMOTE_DOMAIN, keccak256("REMOTE_BRIDGE"));

        checkpoints = new BridgeCheckpointRegistry(
            address(access),
            address(bridge),
            address(registry),
            address(limiter),
            address(accounting),
            address(reserves),
            address(operators),
            address(verifier)
        );
        timelock = new BridgeGovernanceTimelock(address(access), 2 days, 7 days);
    }

    function test_checkpointChainsReconciliationsAndDetectsStateDrift() public {
        BridgeCheckpointRegistry.Checkpoint memory first = checkpoints.capture(
            ASSET_ID, keccak256("remote-state-100"), keccak256("configuration-v1")
        );
        assertEq(checkpoints.requireCurrent(1).checkpointDigest, first.checkpointDigest);
        assertEq(first.previousCheckpoint, bytes32(0));

        limiter.recordMint(ASSET_ID, 100 ether);
        bytes32 observed = checkpoints.currentStateDigest(ASSET_ID);
        vm.expectRevert(
            abi.encodeWithSelector(
                BridgeCheckpointRegistry.CheckpointMismatch.selector, first.stateDigest, observed
            )
        );
        checkpoints.requireCurrent(1);

        BridgeCheckpointRegistry.Checkpoint memory second = checkpoints.capture(
            ASSET_ID, keccak256("remote-state-101"), keccak256("configuration-v1")
        );
        assertEq(second.sequence, 2);
        assertEq(second.previousCheckpoint, first.checkpointDigest);
        assertNotEq(second.checkpointDigest, first.checkpointDigest);
    }

    function test_checkpointCaptureIsKeeperRestricted() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, KEEPER_ROLE
            )
        );
        vm.prank(outsider);
        checkpoints.capture(ASSET_ID, keccak256("remote-state"), keccak256("configuration"));
    }

    function test_timelockEnforcesDelayAndSelfAdministersParameters() public {
        bytes memory callData = abi.encodeCall(BridgeGovernanceTimelock.updateDelay, (3 days));
        bytes32 id = timelock.schedule(
            address(timelock), 0, callData, bytes32(0), keccak256("governance-42"), 1 days
        );
        BridgeGovernanceTimelock.Operation memory operation_ = timelock.operation(id);

        vm.expectRevert(
            abi.encodeWithSelector(
                BridgeGovernanceTimelock.OperationNotReady.selector, id, operation_.executableAt
            )
        );
        timelock.execute(id);

        vm.warp(operation_.executableAt);
        timelock.execute(id);
        assertEq(timelock.minDelay(), 3 days);
        assertTrue(timelock.completed(id));
    }

    function test_guardianCancelsScheduledOperation() public {
        bytes memory callData = abi.encodeCall(BridgeGovernanceTimelock.updateGracePeriod, (8 days));
        bytes32 id = timelock.schedule(
            address(timelock), 0, callData, bytes32(0), keccak256("governance-43"), 2 days
        );
        timelock.cancel(id);

        vm.warp(block.timestamp + 2 days);
        vm.expectRevert(
            abi.encodeWithSelector(BridgeGovernanceTimelock.InvalidOperation.selector, id)
        );
        timelock.execute(id);
    }
}
