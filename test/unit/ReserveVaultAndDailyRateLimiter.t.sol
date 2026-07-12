// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged } from "../../src/access/ProtocolAccessManager.sol";
import { DailyRateLimiter } from "../../src/core/DailyRateLimiter.sol";
import { ReserveVault } from "../../src/core/ReserveVault.sol";
import { MockERC20, UnitTestBase } from "./helpers/UnitTestBase.sol";

contract ReserveVaultTest is UnitTestBase {
    bytes32 internal constant ASSET_ID = keccak256("RESERVE_ASSET");

    ReserveVault internal vault;
    MockERC20 internal token;

    function setUp() public override {
        super.setUp();
        _grantToSelf(ASSET_ADMIN_ROLE);
        _grantToSelf(GUARDIAN_ROLE);
        _grantToSelf(BRIDGE_ROLE);
        vault = new ReserveVault(address(access));
        token = new MockERC20("Reserve", "RSV", 18);
    }

    function test_registerAssetInitializesReserveAndIndexes() public {
        vault.registerAsset(ASSET_ID, address(token));
        ReserveVault.AssetReserve memory reserve = vault.getReserve(ASSET_ID);
        assertEq(reserve.token, address(token));
        assertTrue(reserve.depositsEnabled);
        assertTrue(reserve.withdrawalsEnabled);
        assertEq(reserve.lockedBalance, 0);
        assertTrue(vault.isAssetRegistered(ASSET_ID));
        assertEq(vault.assetIdForToken(address(token)), ASSET_ID);
        assertEq(vault.registeredAssetCount(), 1);
        assertEq(vault.registeredAssetAt(0), ASSET_ID);
    }

    function test_registerValidatesAssetAndToken() public {
        vm.expectRevert(ReserveVault.InvalidAssetId.selector);
        vault.registerAsset(bytes32(0), address(token));
        vm.expectRevert(ReserveVault.ZeroAddress.selector);
        vault.registerAsset(ASSET_ID, address(0));
        vm.expectRevert(ReserveVault.ZeroAddress.selector);
        vault.registerAsset(ASSET_ID, alice);

        vault.registerAsset(ASSET_ID, address(token));
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        vm.expectRevert(
            abi.encodeWithSelector(ReserveVault.AssetAlreadyRegistered.selector, ASSET_ID)
        );
        vault.registerAsset(ASSET_ID, address(other));
    }

    function test_tokenCannotBackTwoAssets() public {
        vault.registerAsset(ASSET_ID, address(token));
        bytes32 secondId = keccak256("SECOND_RESERVE");
        vm.expectRevert(
            abi.encodeWithSelector(
                ReserveVault.TokenAlreadyRegistered.selector, address(token), ASSET_ID
            )
        );
        vault.registerAsset(secondId, address(token));
    }

    function testFuzz_lockAndReleaseMaintainAccounting(uint96 amount) public {
        amount = uint96(bound(amount, 1, type(uint96).max));
        _registerAndFund(alice, amount);
        vault.lockFrom(ASSET_ID, alice, amount);
        ReserveVault.AssetReserve memory locked = vault.getReserve(ASSET_ID);
        assertEq(locked.lockedBalance, amount);
        assertEq(locked.cumulativeLocked, amount);
        assertEq(token.balanceOf(address(vault)), amount);

        vault.release(ASSET_ID, bob, amount);
        ReserveVault.AssetReserve memory released = vault.getReserve(ASSET_ID);
        assertEq(released.lockedBalance, 0);
        assertEq(released.cumulativeReleased, amount);
        assertEq(token.balanceOf(bob), amount);
    }

    function test_refundTracksSeparateCounter() public {
        _registerAndFund(alice, 1000);
        vault.lockFrom(ASSET_ID, alice, 1000);
        vault.refund(ASSET_ID, alice, 250);
        ReserveVault.AssetReserve memory reserve = vault.getReserve(ASSET_ID);
        assertEq(reserve.lockedBalance, 750);
        assertEq(reserve.cumulativeRefunded, 250);
        assertEq(reserve.cumulativeReleased, 0);
        assertEq(token.balanceOf(alice), 250);
    }

    function test_bridgeOperationsValidateAccountAmountAndBalance() public {
        vault.registerAsset(ASSET_ID, address(token));
        vm.expectRevert(ReserveVault.ZeroAddress.selector);
        vault.lockFrom(ASSET_ID, address(0), 1);
        vm.expectRevert(ReserveVault.ZeroAmount.selector);
        vault.lockFrom(ASSET_ID, alice, 0);
        vm.expectRevert(ReserveVault.ZeroAddress.selector);
        vault.release(ASSET_ID, address(0), 1);
        vm.expectRevert(ReserveVault.ZeroAmount.selector);
        vault.release(ASSET_ID, alice, 0);
        vm.expectRevert(
            abi.encodeWithSelector(ReserveVault.InsufficientLockedBalance.selector, ASSET_ID, 0, 1)
        );
        vault.release(ASSET_ID, alice, 1);
    }

    function test_operationFlagsControlDepositsAndWithdrawals() public {
        _registerAndFund(alice, 100);
        vault.setAssetOperations(ASSET_ID, false, true);
        vm.expectRevert(abi.encodeWithSelector(ReserveVault.DepositsDisabled.selector, ASSET_ID));
        vault.lockFrom(ASSET_ID, alice, 100);

        vault.setAssetOperations(ASSET_ID, true, true);
        vault.lockFrom(ASSET_ID, alice, 100);
        vault.setAssetOperations(ASSET_ID, true, false);
        vm.expectRevert(abi.encodeWithSelector(ReserveVault.WithdrawalsDisabled.selector, ASSET_ID));
        vault.release(ASSET_ID, bob, 1);
    }

    function test_guardianCanPauseAssetOperations() public {
        vault.registerAsset(ASSET_ID, address(token));
        vault.pauseAsset(ASSET_ID);
        ReserveVault.AssetReserve memory reserve = vault.getReserve(ASSET_ID);
        assertFalse(reserve.depositsEnabled);
        assertFalse(reserve.withdrawalsEnabled);
        vm.expectRevert(ReserveVault.OperationsUnchanged.selector);
        vault.pauseAsset(ASSET_ID);
    }

    function test_operationsRejectUnchangedConfiguration() public {
        vault.registerAsset(ASSET_ID, address(token));
        vm.expectRevert(ReserveVault.OperationsUnchanged.selector);
        vault.setAssetOperations(ASSET_ID, true, true);
    }

    function test_governorCanWithdrawOnlySurplus() public {
        _registerAndFund(alice, 1000);
        vault.lockFrom(ASSET_ID, alice, 1000);
        token.mint(address(vault), 250);
        assertEq(vault.surplusOf(ASSET_ID), 250);

        vault.withdrawSurplus(ASSET_ID, treasury, 200);
        assertEq(token.balanceOf(treasury), 200);
        assertEq(vault.surplusOf(ASSET_ID), 50);
        vm.expectRevert(
            abi.encodeWithSelector(ReserveVault.InsufficientSurplus.selector, ASSET_ID, 50, 51)
        );
        vault.withdrawSurplus(ASSET_ID, treasury, 51);
    }

    function test_feeChargingTokenIsRejectedOnLock() public {
        token.setFeeBps(100);
        _registerAndFund(alice, 1000);
        vm.expectRevert(
            abi.encodeWithSelector(
                ReserveVault.UnsupportedTokenBehavior.selector, address(token), 1000, 990
            )
        );
        vault.lockFrom(ASSET_ID, alice, 1000);
    }

    function test_rolesRestrictAdministrationBridgeAndSurplusActions() public {
        vault.registerAsset(ASSET_ID, address(token));
        vm.startPrank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, ASSET_ADMIN_ROLE
            )
        );
        vault.setAssetOperations(ASSET_ID, false, false);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, BRIDGE_ROLE
            )
        );
        vault.lockFrom(ASSET_ID, alice, 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, GOVERNOR_ROLE
            )
        );
        vault.withdrawSurplus(ASSET_ID, outsider, 1);
        vm.stopPrank();
    }

    function test_unknownAssetAndIndexRevert() public {
        vm.expectRevert(abi.encodeWithSelector(ReserveVault.AssetNotRegistered.selector, ASSET_ID));
        vault.getReserve(ASSET_ID);
        vm.expectRevert(abi.encodeWithSelector(ReserveVault.IndexOutOfBounds.selector, 0, 0));
        vault.registeredAssetAt(0);
    }

    function _registerAndFund(address owner, uint256 amount) internal {
        vault.registerAsset(ASSET_ID, address(token));
        token.mint(owner, amount);
        vm.prank(owner);
        token.approve(address(vault), amount);
    }
}

contract DailyRateLimiterTest is UnitTestBase {
    bytes32 internal constant ASSET_ID = keccak256("LIMITED_ASSET");
    uint128 internal constant MINT_LIMIT = 1000;
    uint128 internal constant BURN_LIMIT = 600;

    DailyRateLimiter internal limiter;

    function setUp() public override {
        super.setUp();
        _grantToSelf(ASSET_ADMIN_ROLE);
        _grantToSelf(GUARDIAN_ROLE);
        _grantToSelf(BRIDGE_ROLE);
        limiter = new DailyRateLimiter(address(access));
    }

    function test_configurePolicyStoresLimitsAndRevision() public {
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 2500);
        DailyRateLimiter.RateLimitPolicy memory policy = limiter.getPolicy(ASSET_ID);
        assertEq(policy.dailyMintLimit, MINT_LIMIT);
        assertEq(policy.dailyBurnLimit, BURN_LIMIT);
        assertEq(policy.counterflowCreditBps, 2500);
        assertEq(policy.revision, 1);
        assertTrue(policy.enabled);
        assertTrue(policy.configured);
        assertEq(limiter.remainingMint(ASSET_ID), MINT_LIMIT);
        assertEq(limiter.remainingBurn(ASSET_ID), BURN_LIMIT);
    }

    function test_policyValidationRejectsInvalidValuesAndDuplicates() public {
        vm.expectRevert(DailyRateLimiter.InvalidAssetId.selector);
        limiter.configurePolicy(bytes32(0), MINT_LIMIT, BURN_LIMIT, 0);
        vm.expectPartialRevert(DailyRateLimiter.InvalidDailyLimit.selector);
        limiter.configurePolicy(ASSET_ID, 0, BURN_LIMIT, 0);
        vm.expectPartialRevert(DailyRateLimiter.InvalidDailyLimit.selector);
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, 0, 0);
        vm.expectRevert(
            abi.encodeWithSelector(DailyRateLimiter.InvalidCounterflowCredit.selector, 10_001)
        );
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 10_001);

        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        vm.expectRevert(
            abi.encodeWithSelector(DailyRateLimiter.PolicyAlreadyConfigured.selector, ASSET_ID)
        );
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
    }

    function test_mintDirectionEnforcesConfiguredCapacity() public {
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        limiter.recordMint(ASSET_ID, 700);
        assertEq(limiter.remainingMint(ASSET_ID), 300);
        assertEq(limiter.getCurrentBucket(ASSET_ID).capacityUsed, 700);

        vm.expectRevert(
            abi.encodeWithSelector(
                DailyRateLimiter.MintLimitExceeded.selector,
                ASSET_ID,
                limiter.currentDay(),
                301,
                300
            )
        );
        limiter.recordMint(ASSET_ID, 301);
        limiter.recordMint(ASSET_ID, 300);
        assertEq(limiter.remainingMint(ASSET_ID), 0);
    }

    function test_burnDirectionEnforcesLimitWhenMintCapacityIsUnused() public {
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 5000);
        DailyRateLimiter.DailyBucket memory first = limiter.recordBurn(ASSET_ID, 400);
        assertEq(first.capacityUsed, 0);
        assertEq(first.grossBurned, 400);
        assertEq(limiter.remainingBurn(ASSET_ID), 200);

        vm.expectRevert(
            abi.encodeWithSelector(
                DailyRateLimiter.BurnLimitExceeded.selector,
                ASSET_ID,
                limiter.currentDay(),
                201,
                200
            )
        );
        limiter.recordBurn(ASSET_ID, 201);
        DailyRateLimiter.DailyBucket memory complete = limiter.recordBurn(ASSET_ID, 200);
        assertEq(complete.capacityUsed, 0);
        assertEq(limiter.remainingBurn(ASSET_ID), 0);
    }

    function test_dailyRolloverStartsFreshDirectionalCapacity() public {
        uint256 startOfDay = block.timestamp / 1 days * 1 days;
        vm.warp(startOfDay + 12 hours);
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        uint64 firstDay = limiter.currentDay();
        limiter.recordMint(ASSET_ID, 800);
        assertEq(limiter.getBucket(ASSET_ID, firstDay).capacityUsed, 800);

        vm.warp(startOfDay + 1 days);
        assertEq(limiter.currentDay(), firstDay + 1);
        assertEq(limiter.remainingMint(ASSET_ID), MINT_LIMIT);
        assertEq(limiter.remainingBurn(ASSET_ID), BURN_LIMIT);
        assertEq(limiter.getCurrentBucket(ASSET_ID).capacityUsed, 0);
        assertEq(limiter.getCurrentBucket(ASSET_ID).grossBurned, 0);
    }

    function test_updatePolicyCannotMoveLimitsBelowCurrentUsage() public {
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        limiter.recordMint(ASSET_ID, 700);
        vm.expectPartialRevert(DailyRateLimiter.LimitBelowCurrentUsage.selector);
        limiter.updatePolicy(ASSET_ID, 699, BURN_LIMIT, 0);

        limiter.recordBurn(ASSET_ID, 400);
        vm.expectPartialRevert(DailyRateLimiter.LimitBelowCurrentUsage.selector);
        limiter.updatePolicy(ASSET_ID, MINT_LIMIT, 399, 0);
    }

    function test_updatePolicyAdvancesRevisionAndAppliesLimits() public {
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        limiter.updatePolicy(ASSET_ID, 2000, 1500, 1000);
        DailyRateLimiter.RateLimitPolicy memory policy = limiter.getPolicy(ASSET_ID);
        assertEq(policy.dailyMintLimit, 2000);
        assertEq(policy.dailyBurnLimit, 1500);
        assertEq(policy.counterflowCreditBps, 1000);
        assertEq(policy.revision, 2);
    }

    function test_disableAndGuardianSuspensionBlockRecording() public {
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        limiter.setPolicyEnabled(ASSET_ID, false);
        assertEq(limiter.remainingMint(ASSET_ID), 0);
        assertEq(limiter.remainingBurn(ASSET_ID), 0);
        vm.expectRevert(abi.encodeWithSelector(DailyRateLimiter.PolicyDisabled.selector, ASSET_ID));
        limiter.recordMint(ASSET_ID, 1);

        limiter.setPolicyEnabled(ASSET_ID, true);
        limiter.suspendPolicy(ASSET_ID);
        vm.expectRevert(abi.encodeWithSelector(DailyRateLimiter.PolicyDisabled.selector, ASSET_ID));
        limiter.recordBurn(ASSET_ID, 1);
    }

    function test_recordingRejectsZeroAndUnconfiguredAsset() public {
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        vm.expectRevert(DailyRateLimiter.ZeroAmount.selector);
        limiter.recordMint(ASSET_ID, 0);
        vm.expectRevert(DailyRateLimiter.ZeroAmount.selector);
        limiter.recordBurn(ASSET_ID, 0);

        bytes32 unknown = keccak256("UNKNOWN");
        vm.expectRevert(
            abi.encodeWithSelector(DailyRateLimiter.PolicyNotConfigured.selector, unknown)
        );
        limiter.getPolicy(unknown);
        assertEq(limiter.remainingMint(unknown), 0);
        assertEq(limiter.remainingBurn(unknown), 0);
    }

    function test_rolesRestrictPolicyAndRecordingOperations() public {
        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, ASSET_ADMIN_ROLE
            )
        );
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);

        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, BRIDGE_ROLE
            )
        );
        limiter.recordMint(ASSET_ID, 1);
    }

    function testFuzz_recordMintWithinCapacityUpdatesRemaining(uint16 amount) public {
        amount = uint16(bound(amount, 1, MINT_LIMIT));
        limiter.configurePolicy(ASSET_ID, MINT_LIMIT, BURN_LIMIT, 0);
        DailyRateLimiter.DailyBucket memory bucket = limiter.recordMint(ASSET_ID, amount);
        assertEq(bucket.capacityUsed, amount);
        assertEq(limiter.remainingMint(ASSET_ID), MINT_LIMIT - amount);
    }
}
