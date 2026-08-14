// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Test } from "forge-std/Test.sol";

import { BridgeRiskEngine } from "../../src/risk/BridgeRiskEngine.sol";

contract BridgeRiskEngineTest is Test {
    BridgeRiskEngine internal engine;

    function setUp() public {
        engine = new BridgeRiskEngine();
    }

    function test_assessCombinesBackingInflightFlowAndQuorumStress() public view {
        BridgeRiskEngine.DomainSnapshot memory snapshot = BridgeRiskEngine.DomainSnapshot({
            canonicalReserves: 500 ether,
            remoteBacking: 1500 ether,
            wrappedSupply: 1600 ether,
            pendingInbound: 200 ether,
            pendingOutboundRefunds: 100 ether,
            grossMintedToday: 800 ether,
            dailyMintLimit: 1000 ether,
            activeOperatorWeight: 100,
            eligibleOperatorWeight: 80,
            quorumBps: 6670
        });
        BridgeRiskEngine.StressParameters memory stress = BridgeRiskEngine.StressParameters({
            canonicalReserveHaircutBps: 1000,
            remoteBackingHaircutBps: 2000,
            inboundFailureBps: 5000,
            operatorFailureBps: 2500,
            minimumCoverageBps: 10_000
        });

        BridgeRiskEngine.Assessment memory result = engine.assess(snapshot, stress);

        assertEq(result.stressedCanonicalReserves, 450 ether);
        assertEq(result.stressedRemoteBacking, 1200 ether);
        assertEq(result.stressedAssets, 1650 ether);
        assertEq(result.contingentInboundLiability, 100 ether);
        assertEq(result.totalLiabilities, 1800 ether);
        assertEq(result.coverageBps, 9166);
        assertEq(result.coverageShortfall, 150 ether);
        assertEq(result.requiredQuorumWeight, 67);
        assertEq(result.stressedEligibleWeight, 60);
        assertEq(result.mintUtilizationBps, 8000);
        assertEq(result.riskScoreBps, 2500);
        assertFalse(result.quorumReachable);
        assertFalse(result.solvent);
        assertEq(uint8(result.tier), uint8(BridgeRiskEngine.RiskTier.Restricted));
        assertNotEq(result.assessmentDigest, bytes32(0));
    }

    function test_assessClassifiesHealthyDomainAsCore() public view {
        BridgeRiskEngine.DomainSnapshot memory snapshot = BridgeRiskEngine.DomainSnapshot({
            canonicalReserves: 500 ether,
            remoteBacking: 1500 ether,
            wrappedSupply: 1000 ether,
            pendingInbound: 0,
            pendingOutboundRefunds: 0,
            grossMintedToday: 600 ether,
            dailyMintLimit: 1000 ether,
            activeOperatorWeight: 100,
            eligibleOperatorWeight: 70,
            quorumBps: 6670
        });
        BridgeRiskEngine.StressParameters memory stress = BridgeRiskEngine.StressParameters({
            canonicalReserveHaircutBps: 0,
            remoteBackingHaircutBps: 0,
            inboundFailureBps: 0,
            operatorFailureBps: 0,
            minimumCoverageBps: 10_000
        });

        BridgeRiskEngine.Assessment memory result = engine.assess(snapshot, stress);

        assertEq(result.coverageBps, 20_000);
        assertEq(result.coverageShortfall, 0);
        assertTrue(result.quorumReachable);
        assertTrue(result.solvent);
        assertFalse(result.grossMintLimitBreached);
        assertEq(uint8(result.tier), uint8(BridgeRiskEngine.RiskTier.Core));
    }

    function test_assessRestrictsGrossFlowBeyondConfiguredLimit() public view {
        BridgeRiskEngine.DomainSnapshot memory snapshot = BridgeRiskEngine.DomainSnapshot({
            canonicalReserves: 0,
            remoteBacking: 2000,
            wrappedSupply: 1000,
            pendingInbound: 0,
            pendingOutboundRefunds: 0,
            grossMintedToday: 1001,
            dailyMintLimit: 1000,
            activeOperatorWeight: 100,
            eligibleOperatorWeight: 100,
            quorumBps: 6670
        });
        BridgeRiskEngine.StressParameters memory stress = BridgeRiskEngine.StressParameters({
            canonicalReserveHaircutBps: 0,
            remoteBackingHaircutBps: 0,
            inboundFailureBps: 0,
            operatorFailureBps: 0,
            minimumCoverageBps: 10_000
        });

        BridgeRiskEngine.Assessment memory result = engine.assess(snapshot, stress);

        assertTrue(result.grossMintLimitBreached);
        assertEq(result.mintUtilizationBps, 10_010);
        assertEq(uint8(result.tier), uint8(BridgeRiskEngine.RiskTier.Restricted));
    }

    function test_assessRejectsInvalidBasisPointsAndZeroMintLimit() public {
        BridgeRiskEngine.DomainSnapshot memory snapshot;
        snapshot.dailyMintLimit = 1;
        snapshot.quorumBps = 10_001;
        BridgeRiskEngine.StressParameters memory stress;

        vm.expectRevert(abi.encodeWithSelector(BridgeRiskEngine.InvalidBps.selector, 10_001));
        engine.assess(snapshot, stress);

        snapshot.quorumBps = 6670;
        snapshot.dailyMintLimit = 0;
        vm.expectRevert(BridgeRiskEngine.ZeroMintLimit.selector);
        engine.assess(snapshot, stress);
    }
}
