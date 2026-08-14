// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AmountMath } from "../libraries/AmountMath.sol";

/// @title BridgeRiskEngine
/// @notice Deterministic stress model for bridge backing, flow, and quorum conditions.
contract BridgeRiskEngine {
    using AmountMath for uint256;

    uint256 public constant BPS_DENOMINATOR = 10_000;

    enum RiskTier {
        Core,
        Standard,
        Elevated,
        Restricted
    }

    struct DomainSnapshot {
        uint256 canonicalReserves;
        uint256 remoteBacking;
        uint256 wrappedSupply;
        uint256 pendingInbound;
        uint256 pendingOutboundRefunds;
        uint256 grossMintedToday;
        uint256 dailyMintLimit;
        uint256 activeOperatorWeight;
        uint256 eligibleOperatorWeight;
        uint16 quorumBps;
    }

    struct StressParameters {
        uint16 canonicalReserveHaircutBps;
        uint16 remoteBackingHaircutBps;
        uint16 inboundFailureBps;
        uint16 operatorFailureBps;
        uint16 minimumCoverageBps;
    }

    struct Assessment {
        uint256 stressedCanonicalReserves;
        uint256 stressedRemoteBacking;
        uint256 stressedAssets;
        uint256 contingentInboundLiability;
        uint256 totalLiabilities;
        uint256 coverageBps;
        uint256 coverageShortfall;
        uint256 requiredQuorumWeight;
        uint256 stressedEligibleWeight;
        uint256 mintUtilizationBps;
        uint256 riskScoreBps;
        RiskTier tier;
        bool quorumReachable;
        bool grossMintLimitBreached;
        bool solvent;
        bytes32 assessmentDigest;
    }

    error InvalidBps(uint256 supplied);
    error ZeroMintLimit();

    function assess(DomainSnapshot calldata snapshot, StressParameters calldata stress)
        external
        pure
        returns (Assessment memory result)
    {
        _validate(snapshot, stress);

        result.stressedCanonicalReserves = snapshot.canonicalReserves
            - snapshot.canonicalReserves
                .calculateFee(stress.canonicalReserveHaircutBps, AmountMath.Rounding.Down);
        result.stressedRemoteBacking = snapshot.remoteBacking
            - snapshot.remoteBacking
                .calculateFee(stress.remoteBackingHaircutBps, AmountMath.Rounding.Down);
        result.stressedAssets = result.stressedCanonicalReserves + result.stressedRemoteBacking;
        result.contingentInboundLiability =
            snapshot.pendingInbound.calculateFee(stress.inboundFailureBps, AmountMath.Rounding.Up);
        result.totalLiabilities = snapshot.wrappedSupply + snapshot.pendingOutboundRefunds
            + result.contingentInboundLiability;
        result.coverageBps = result.totalLiabilities == 0
            ? type(uint16).max
            : AmountMath.mulDiv(
                result.stressedAssets,
                BPS_DENOMINATOR,
                result.totalLiabilities,
                AmountMath.Rounding.Down
            );
        uint256 requiredAssets = AmountMath.mulDiv(
            result.totalLiabilities,
            stress.minimumCoverageBps,
            BPS_DENOMINATOR,
            AmountMath.Rounding.Up
        );
        result.coverageShortfall =
            requiredAssets > result.stressedAssets ? requiredAssets - result.stressedAssets : 0;

        result.requiredQuorumWeight = AmountMath.mulDiv(
            snapshot.activeOperatorWeight,
            snapshot.quorumBps,
            BPS_DENOMINATOR,
            AmountMath.Rounding.Up
        );
        result.stressedEligibleWeight = snapshot.eligibleOperatorWeight
            - snapshot.eligibleOperatorWeight
                .calculateFee(stress.operatorFailureBps, AmountMath.Rounding.Down);
        result.quorumReachable = result.stressedEligibleWeight >= result.requiredQuorumWeight;

        result.mintUtilizationBps = AmountMath.mulDiv(
            snapshot.grossMintedToday,
            BPS_DENOMINATOR,
            snapshot.dailyMintLimit,
            AmountMath.Rounding.Down
        );
        result.grossMintLimitBreached = snapshot.grossMintedToday > snapshot.dailyMintLimit;
        result.riskScoreBps =
            (uint256(stress.canonicalReserveHaircutBps)
                    * 2500
                    + uint256(stress.remoteBackingHaircutBps)
                    * 2500
                    + uint256(stress.inboundFailureBps)
                    * 2000
                    + uint256(stress.operatorFailureBps)
                    * 3000) / BPS_DENOMINATOR;
        result.solvent = result.coverageShortfall == 0;
        result.tier = _tier(result, stress.minimumCoverageBps);
        result.assessmentDigest =
            keccak256(abi.encode("ARDENT_RISK_ASSESSMENT_V1", snapshot, stress, result));
    }

    function _validate(DomainSnapshot calldata snapshot, StressParameters calldata stress)
        internal
        pure
    {
        if (snapshot.dailyMintLimit == 0) revert ZeroMintLimit();
        if (snapshot.quorumBps > BPS_DENOMINATOR) revert InvalidBps(snapshot.quorumBps);
        uint16[5] memory values = [
            stress.canonicalReserveHaircutBps,
            stress.remoteBackingHaircutBps,
            stress.inboundFailureBps,
            stress.operatorFailureBps,
            stress.minimumCoverageBps
        ];
        for (uint256 i; i < values.length; ++i) {
            if (values[i] > BPS_DENOMINATOR) revert InvalidBps(values[i]);
        }
    }

    function _tier(Assessment memory result, uint256 minimumCoverageBps)
        internal
        pure
        returns (RiskTier)
    {
        if (
            !result.quorumReachable || !result.solvent || result.grossMintLimitBreached
                || result.coverageBps < minimumCoverageBps
        ) return RiskTier.Restricted;
        if (result.riskScoreBps >= 6000 || result.mintUtilizationBps >= 9000) {
            return RiskTier.Elevated;
        }
        if (result.riskScoreBps >= 2500 || result.mintUtilizationBps >= 7000) {
            return RiskTier.Standard;
        }
        return RiskTier.Core;
    }
}
