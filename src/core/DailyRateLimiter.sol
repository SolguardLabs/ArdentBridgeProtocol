// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";

/// @title DailyRateLimiter
/// @notice Tracks per-asset mint and burn throughput in UTC-aligned daily buckets.
contract DailyRateLimiter is AccessManaged {
    struct RateLimitPolicy {
        uint128 dailyMintLimit;
        uint128 dailyBurnLimit;
        uint16 counterflowCreditBps;
        uint64 revision;
        bool enabled;
        bool configured;
    }

    struct DailyBucket {
        uint256 grossMinted;
        uint256 grossBurned;
        uint256 capacityUsed;
    }

    error InvalidAssetId();
    error PolicyNotConfigured(bytes32 assetId);
    error PolicyAlreadyConfigured(bytes32 assetId);
    error PolicyDisabled(bytes32 assetId);
    error InvalidDailyLimit(uint128 mintLimit, uint128 burnLimit);
    error InvalidCounterflowCredit(uint16 suppliedBps);
    error ZeroAmount();
    error MintLimitExceeded(bytes32 assetId, uint64 day, uint256 requested, uint256 remaining);
    error BurnLimitExceeded(bytes32 assetId, uint64 day, uint256 requested, uint256 remaining);
    error BurnReversalExceedsBucket(
        bytes32 assetId, uint64 day, uint256 requested, uint256 recorded
    );
    error InvalidRestoredCredit(uint256 restoredCredit, uint256 amount);
    error LimitBelowCurrentUsage(
        bytes32 assetId, uint64 day, uint256 mintCapacityUsed, uint256 grossBurned
    );
    error RevisionOverflow(bytes32 assetId);
    error DayOverflow(uint256 day);

    event PolicyConfigured(
        bytes32 indexed assetId,
        uint128 dailyMintLimit,
        uint128 dailyBurnLimit,
        uint16 counterflowCreditBps,
        uint64 revision
    );
    event PolicyStatusChanged(bytes32 indexed assetId, bool enabled, uint64 revision);
    event MintCapacityConsumed(
        bytes32 indexed assetId,
        uint64 indexed day,
        uint256 amount,
        uint256 grossMinted,
        uint256 capacityUsed
    );
    event BurnCapacityConsumed(
        bytes32 indexed assetId,
        uint64 indexed day,
        uint256 amount,
        uint256 grossBurned,
        uint256 capacityCredit,
        uint256 capacityUsed
    );
    event BurnCapacityRestored(
        bytes32 indexed assetId,
        uint64 indexed day,
        uint256 amount,
        uint256 restoredCredit,
        uint256 grossBurned,
        uint256 capacityUsed
    );

    uint256 public constant BPS_DENOMINATOR = 10_000;

    mapping(bytes32 assetId => RateLimitPolicy policy) private _policies;
    mapping(bytes32 assetId => mapping(uint64 day => DailyBucket bucket)) private _buckets;

    constructor(address authority_) AccessManaged(authority_) { }

    function configurePolicy(
        bytes32 assetId,
        uint128 dailyMintLimit,
        uint128 dailyBurnLimit,
        uint16 counterflowCreditBps
    ) external onlyRole(Roles.ASSET_ADMIN) {
        if (assetId == bytes32(0)) revert InvalidAssetId();
        RateLimitPolicy storage policy = _policies[assetId];
        if (policy.configured) revert PolicyAlreadyConfigured(assetId);
        _validatePolicy(dailyMintLimit, dailyBurnLimit, counterflowCreditBps);

        policy.dailyMintLimit = dailyMintLimit;
        policy.dailyBurnLimit = dailyBurnLimit;
        policy.counterflowCreditBps = counterflowCreditBps;
        policy.revision = 1;
        policy.enabled = true;
        policy.configured = true;

        emit PolicyConfigured(assetId, dailyMintLimit, dailyBurnLimit, counterflowCreditBps, 1);
    }

    function updatePolicy(
        bytes32 assetId,
        uint128 dailyMintLimit,
        uint128 dailyBurnLimit,
        uint16 counterflowCreditBps
    ) external onlyRole(Roles.ASSET_ADMIN) {
        RateLimitPolicy storage policy = _requirePolicy(assetId);
        _validatePolicy(dailyMintLimit, dailyBurnLimit, counterflowCreditBps);

        uint64 day = currentDay();
        DailyBucket storage bucket = _buckets[assetId][day];
        if (bucket.capacityUsed > dailyMintLimit || bucket.grossBurned > dailyBurnLimit) {
            revert LimitBelowCurrentUsage(assetId, day, bucket.capacityUsed, bucket.grossBurned);
        }

        uint64 revision = _nextRevision(assetId, policy.revision);
        policy.dailyMintLimit = dailyMintLimit;
        policy.dailyBurnLimit = dailyBurnLimit;
        policy.counterflowCreditBps = counterflowCreditBps;
        policy.revision = revision;

        emit PolicyConfigured(
            assetId, dailyMintLimit, dailyBurnLimit, counterflowCreditBps, revision
        );
    }

    function setPolicyEnabled(bytes32 assetId, bool enabled) external onlyRole(Roles.ASSET_ADMIN) {
        RateLimitPolicy storage policy = _requirePolicy(assetId);
        uint64 revision = _nextRevision(assetId, policy.revision);
        policy.enabled = enabled;
        policy.revision = revision;
        emit PolicyStatusChanged(assetId, enabled, revision);
    }

    function suspendPolicy(bytes32 assetId) external onlyRole(Roles.GUARDIAN) {
        RateLimitPolicy storage policy = _requirePolicy(assetId);
        uint64 revision = _nextRevision(assetId, policy.revision);
        policy.enabled = false;
        policy.revision = revision;
        emit PolicyStatusChanged(assetId, false, revision);
    }

    /// @notice Consumes mint capacity from the current day's bucket.
    function recordMint(bytes32 assetId, uint256 amount)
        external
        onlyRole(Roles.BRIDGE)
        returns (DailyBucket memory updatedBucket)
    {
        if (amount == 0) revert ZeroAmount();
        RateLimitPolicy storage policy = _requireEnabledPolicy(assetId);
        uint64 day = currentDay();
        DailyBucket storage bucket = _buckets[assetId][day];

        uint256 remaining = _remaining(policy.dailyMintLimit, bucket.capacityUsed);
        if (amount > remaining) revert MintLimitExceeded(assetId, day, amount, remaining);

        bucket.grossMinted += amount;
        bucket.capacityUsed += amount;
        updatedBucket = bucket;

        emit MintCapacityConsumed(assetId, day, amount, bucket.grossMinted, bucket.capacityUsed);
    }

    /// @notice Records outbound throughput and applies its configured counterflow credit.
    function recordBurn(bytes32 assetId, uint256 amount)
        external
        onlyRole(Roles.BRIDGE)
        returns (DailyBucket memory updatedBucket)
    {
        if (amount == 0) revert ZeroAmount();
        RateLimitPolicy storage policy = _requireEnabledPolicy(assetId);
        uint64 day = currentDay();
        DailyBucket storage bucket = _buckets[assetId][day];

        uint256 remaining = _remaining(policy.dailyBurnLimit, bucket.grossBurned);
        if (amount > remaining) revert BurnLimitExceeded(assetId, day, amount, remaining);

        bucket.grossBurned += amount;
        uint256 nominalCredit = _calculateCredit(amount, policy.counterflowCreditBps);
        uint256 appliedCredit =
            nominalCredit < bucket.capacityUsed ? nominalCredit : bucket.capacityUsed;
        bucket.capacityUsed -= appliedCredit;
        updatedBucket = bucket;

        emit BurnCapacityConsumed(
            assetId, day, amount, bucket.grossBurned, appliedCredit, bucket.capacityUsed
        );
    }

    function restoreBurnCredit(bytes32 assetId, uint64 day, uint256 amount, uint256 restoredCredit)
        external
        onlyRole(Roles.BRIDGE)
        returns (DailyBucket memory updatedBucket)
    {
        if (amount == 0) revert ZeroAmount();
        if (restoredCredit > amount) revert InvalidRestoredCredit(restoredCredit, amount);
        _requirePolicy(assetId);
        DailyBucket storage bucket = _buckets[assetId][day];
        if (amount > bucket.grossBurned) {
            revert BurnReversalExceedsBucket(assetId, day, amount, bucket.grossBurned);
        }

        bucket.grossBurned -= amount;
        bucket.capacityUsed += restoredCredit;
        updatedBucket = bucket;

        emit BurnCapacityRestored(
            assetId, day, amount, restoredCredit, bucket.grossBurned, bucket.capacityUsed
        );
    }

    function getPolicy(bytes32 assetId) external view returns (RateLimitPolicy memory) {
        return _requirePolicy(assetId);
    }

    function currentDay() public view returns (uint64) {
        uint256 day = block.timestamp / 1 days;
        if (day > type(uint64).max) revert DayOverflow(day);
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint64(day);
    }

    function getCurrentBucket(bytes32 assetId) external view returns (DailyBucket memory) {
        return _buckets[assetId][currentDay()];
    }

    function getBucket(bytes32 assetId, uint64 day) external view returns (DailyBucket memory) {
        return _buckets[assetId][day];
    }

    function remainingMint(bytes32 assetId) public view returns (uint256) {
        RateLimitPolicy storage policy = _policies[assetId];
        if (!policy.configured || !policy.enabled) return 0;
        return _remaining(policy.dailyMintLimit, _buckets[assetId][currentDay()].capacityUsed);
    }

    function remainingBurn(bytes32 assetId) public view returns (uint256) {
        RateLimitPolicy storage policy = _policies[assetId];
        if (!policy.configured || !policy.enabled) return 0;
        return _remaining(policy.dailyBurnLimit, _buckets[assetId][currentDay()].grossBurned);
    }

    function _requirePolicy(bytes32 assetId)
        internal
        view
        returns (RateLimitPolicy storage policy)
    {
        policy = _policies[assetId];
        if (!policy.configured) revert PolicyNotConfigured(assetId);
    }

    function _requireEnabledPolicy(bytes32 assetId)
        internal
        view
        returns (RateLimitPolicy storage policy)
    {
        policy = _requirePolicy(assetId);
        if (!policy.enabled) revert PolicyDisabled(assetId);
    }

    function _validatePolicy(
        uint128 dailyMintLimit,
        uint128 dailyBurnLimit,
        uint16 counterflowCreditBps
    ) internal pure {
        if (dailyMintLimit == 0 || dailyBurnLimit == 0) {
            revert InvalidDailyLimit(dailyMintLimit, dailyBurnLimit);
        }
        if (counterflowCreditBps > BPS_DENOMINATOR) {
            revert InvalidCounterflowCredit(counterflowCreditBps);
        }
    }

    function _calculateCredit(uint256 amount, uint16 creditBps) internal pure returns (uint256) {
        // `amount` has already been bounded by the uint128 daily burn limit.
        return amount * creditBps / BPS_DENOMINATOR;
    }

    function _remaining(uint256 limit, uint256 used) internal pure returns (uint256) {
        return used >= limit ? 0 : limit - used;
    }

    function _nextRevision(bytes32 assetId, uint64 current) internal pure returns (uint64) {
        if (current == type(uint64).max) revert RevisionOverflow(assetId);
        return current + 1;
    }
}
