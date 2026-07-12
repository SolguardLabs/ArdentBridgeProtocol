// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged } from "../../src/access/ProtocolAccessManager.sol";
import { AssetRegistry } from "../../src/core/AssetRegistry.sol";
import { FeeController } from "../../src/core/FeeController.sol";
import { BridgeTypes } from "../../src/types/BridgeTypes.sol";
import { MockERC20, UnitTestBase } from "./helpers/UnitTestBase.sol";

contract AssetRegistryTest is UnitTestBase {
    bytes32 internal constant ASSET_ID = keccak256("ASSET_A");
    bytes32 internal constant DOMAIN = keccak256("REMOTE_DOMAIN");
    bytes32 internal constant REMOTE_ASSET = keccak256("REMOTE_ASSET");

    AssetRegistry internal registry;
    MockERC20 internal localToken;
    MockERC20 internal wrappedToken;

    function setUp() public override {
        super.setUp();
        _grantToSelf(ASSET_ADMIN_ROLE);
        _grantToSelf(GUARDIAN_ROLE);
        registry = new AssetRegistry(address(access));
        localToken = new MockERC20("Local", "LOC", 18);
        wrappedToken = new MockERC20("Wrapped", "WRP", 18);
    }

    function test_registerMintBurnAssetAndValidateDirections() public {
        BridgeTypes.AssetConfig memory config = _mintBurnConfig();
        registry.registerAsset(ASSET_ID, config);

        assertTrue(registry.isRegistered(ASSET_ID));
        assertEq(registry.assetCount(), 1);
        assertEq(registry.assetIdAt(0), ASSET_ID);
        assertEq(registry.assetForToken(address(wrappedToken)), ASSET_ID);
        assertEq(registry.assetForRoute(DOMAIN, REMOTE_ASSET), ASSET_ID);

        BridgeTypes.AssetConfig memory stored = registry.getAsset(ASSET_ID);
        assertEq(stored.wrappedToken, address(wrappedToken));
        assertEq(uint8(stored.mode), uint8(BridgeTypes.AssetMode.MintBurn));
        assertEq(
            registry.validateInbound(ASSET_ID, DOMAIN, REMOTE_ASSET, 100), address(wrappedToken)
        );
        (address settlementToken, bytes32 remoteAsset) =
            registry.validateOutbound(ASSET_ID, DOMAIN, 1000);
        assertEq(settlementToken, address(wrappedToken));
        assertEq(remoteAsset, REMOTE_ASSET);
    }

    function test_registerLockReleaseAssetUsesLocalSettlementToken() public {
        BridgeTypes.AssetConfig memory config = _lockReleaseConfig();
        registry.registerAsset(ASSET_ID, config);
        assertEq(registry.validateInbound(ASSET_ID, DOMAIN, REMOTE_ASSET, 100), address(localToken));
    }

    function test_registerRejectsInvalidIdentifiersAndConfiguration() public {
        BridgeTypes.AssetConfig memory config = _mintBurnConfig();
        vm.expectRevert(AssetRegistry.InvalidAssetId.selector);
        registry.registerAsset(bytes32(0), config);

        config.originDomain = bytes32(0);
        vm.expectPartialRevert(AssetRegistry.InvalidRemoteRoute.selector);
        registry.registerAsset(ASSET_ID, config);

        config = _mintBurnConfig();
        config.wrappedToken = address(0);
        vm.expectPartialRevert(AssetRegistry.InvalidTokenConfiguration.selector);
        registry.registerAsset(ASSET_ID, config);

        config = _lockReleaseConfig();
        config.localToken = address(0);
        vm.expectPartialRevert(AssetRegistry.InvalidTokenConfiguration.selector);
        registry.registerAsset(ASSET_ID, config);
    }

    function test_registerRejectsUnsupportedDecimalsAndBounds() public {
        BridgeTypes.AssetConfig memory config = _mintBurnConfig();
        config.decimals = 37;
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.UnsupportedDecimals.selector, 37));
        registry.registerAsset(ASSET_ID, config);

        config = _mintBurnConfig();
        config.minTransfer = 0;
        vm.expectPartialRevert(AssetRegistry.InvalidTransferBounds.selector);
        registry.registerAsset(ASSET_ID, config);

        config.minTransfer = 200;
        config.maxTransfer = 100;
        vm.expectPartialRevert(AssetRegistry.InvalidTransferBounds.selector);
        registry.registerAsset(ASSET_ID, config);
    }

    function test_tokenAndRouteCannotBeAssignedToSecondAsset() public {
        registry.registerAsset(ASSET_ID, _mintBurnConfig());
        bytes32 secondId = keccak256("ASSET_B");
        BridgeTypes.AssetConfig memory config = _mintBurnConfig();
        config.originDomain = keccak256("SECOND_DOMAIN");
        config.remoteAsset = keccak256("SECOND_REMOTE");

        vm.expectRevert(
            abi.encodeWithSelector(
                AssetRegistry.TokenAssignedToAnotherAsset.selector, address(wrappedToken), ASSET_ID
            )
        );
        registry.registerAsset(secondId, config);

        MockERC20 secondWrapped = new MockERC20("Second", "SEC", 18);
        config.wrappedToken = address(secondWrapped);
        config.originDomain = DOMAIN;
        config.remoteAsset = REMOTE_ASSET;
        vm.expectRevert(
            abi.encodeWithSelector(
                AssetRegistry.RouteAssignedToAnotherAsset.selector, DOMAIN, REMOTE_ASSET, ASSET_ID
            )
        );
        registry.registerAsset(secondId, config);
    }

    function test_updateReplacesRouteAssignmentAndKeepsSettlementToken() public {
        registry.registerAsset(ASSET_ID, _mintBurnConfig());
        bytes32 newDomain = keccak256("NEW_DOMAIN");
        bytes32 newRemote = keccak256("NEW_REMOTE");
        BridgeTypes.AssetConfig memory next = _mintBurnConfig();
        next.originDomain = newDomain;
        next.remoteAsset = newRemote;

        registry.updateAsset(ASSET_ID, next);
        assertEq(registry.assetForRoute(DOMAIN, REMOTE_ASSET), bytes32(0));
        assertEq(registry.assetForToken(address(wrappedToken)), ASSET_ID);
        assertEq(registry.assetForRoute(newDomain, newRemote), ASSET_ID);
    }

    function test_updateRejectsImmutableSettlementFields() public {
        registry.registerAsset(ASSET_ID, _mintBurnConfig());
        BridgeTypes.AssetConfig memory next = _mintBurnConfig();
        next.wrappedToken = address(new MockERC20("Replacement", "NEW", 6));
        vm.expectRevert(
            abi.encodeWithSelector(AssetRegistry.ImmutableAssetConfiguration.selector, ASSET_ID)
        );
        registry.updateAsset(ASSET_ID, next);
    }

    function test_directionControlsRejectDisabledTransfers() public {
        registry.registerAsset(ASSET_ID, _mintBurnConfig());
        registry.setAssetDirections(ASSET_ID, false, true);
        vm.expectRevert(
            abi.encodeWithSelector(AssetRegistry.InboundTransfersDisabled.selector, ASSET_ID)
        );
        registry.validateInbound(ASSET_ID, DOMAIN, REMOTE_ASSET, 100);

        registry.setAssetDirections(ASSET_ID, true, false);
        vm.expectRevert(
            abi.encodeWithSelector(AssetRegistry.OutboundTransfersDisabled.selector, ASSET_ID)
        );
        registry.validateOutbound(ASSET_ID, DOMAIN, 100);
    }

    function test_guardianCanSuspendBothDirections() public {
        registry.registerAsset(ASSET_ID, _mintBurnConfig());
        registry.suspendAsset(ASSET_ID);
        BridgeTypes.AssetConfig memory stored = registry.getAsset(ASSET_ID);
        assertFalse(stored.inboundEnabled);
        assertFalse(stored.outboundEnabled);
    }

    function test_boundsAndRouteAreValidated() public {
        registry.registerAsset(ASSET_ID, _mintBurnConfig());
        registry.setTransferBounds(ASSET_ID, 50, 500);

        vm.expectPartialRevert(AssetRegistry.TransferAmountOutOfBounds.selector);
        registry.validateInbound(ASSET_ID, DOMAIN, REMOTE_ASSET, 49);
        vm.expectPartialRevert(AssetRegistry.TransferAmountOutOfBounds.selector);
        registry.validateOutbound(ASSET_ID, DOMAIN, 501);
        vm.expectPartialRevert(AssetRegistry.RemoteRouteMismatch.selector);
        registry.validateInbound(ASSET_ID, keccak256("WRONG"), REMOTE_ASSET, 100);
        vm.expectPartialRevert(AssetRegistry.RemoteRouteMismatch.selector);
        registry.validateOutbound(ASSET_ID, keccak256("WRONG"), 100);
    }

    function testFuzz_amountInsideConfiguredBoundsIsAccepted(uint128 amount) public {
        amount = uint128(bound(amount, 10, 1_000_000));
        BridgeTypes.AssetConfig memory config = _mintBurnConfig();
        config.minTransfer = 10;
        config.maxTransfer = 1_000_000;
        registry.registerAsset(ASSET_ID, config);
        assertEq(
            registry.validateInbound(ASSET_ID, DOMAIN, REMOTE_ASSET, amount), address(wrappedToken)
        );
    }

    function test_assetAdministrationIsRoleRestricted() public {
        BridgeTypes.AssetConfig memory config = _mintBurnConfig();
        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, ASSET_ADMIN_ROLE
            )
        );
        registry.registerAsset(ASSET_ID, config);
    }

    function test_unknownAssetViewsRevert() public {
        vm.expectRevert(abi.encodeWithSelector(AssetRegistry.AssetNotRegistered.selector, ASSET_ID));
        registry.getAsset(ASSET_ID);
    }

    function _mintBurnConfig() internal view returns (BridgeTypes.AssetConfig memory) {
        return BridgeTypes.AssetConfig({
            localToken: address(0),
            wrappedToken: address(wrappedToken),
            originDomain: DOMAIN,
            remoteAsset: REMOTE_ASSET,
            decimals: 18,
            minTransfer: 10,
            maxTransfer: 1_000_000,
            mode: BridgeTypes.AssetMode.MintBurn,
            inboundEnabled: true,
            outboundEnabled: true
        });
    }

    function _lockReleaseConfig() internal view returns (BridgeTypes.AssetConfig memory) {
        BridgeTypes.AssetConfig memory config = _mintBurnConfig();
        config.localToken = address(localToken);
        config.wrappedToken = address(0);
        config.mode = BridgeTypes.AssetMode.LockRelease;
        return config;
    }
}

contract FeeControllerTest is UnitTestBase {
    bytes32 internal constant ASSET_ID = keccak256("FEE_ASSET");
    FeeController internal fees;

    function setUp() public override {
        super.setUp();
        _grantToSelf(ASSET_ADMIN_ROLE);
        _grantToSelf(GUARDIAN_ROLE);
        _grantToSelf(TREASURY_ROLE);
        fees = new FeeController(address(access), treasury);
    }

    function test_constructorRequiresTreasury() public {
        vm.expectRevert(FeeController.InvalidTreasury.selector);
        new FeeController(address(access), address(0));
    }

    function test_scheduleQuotesDirectionalFees() public {
        fees.setFeeSchedule(ASSET_ID, 100, 250, 0, 0);
        (uint256 inboundFee, uint256 inboundNet) = fees.quoteInboundFee(ASSET_ID, 10_000);
        (uint256 outboundFee, uint256 outboundNet) = fees.quoteOutboundFee(ASSET_ID, 10_000);
        assertEq(inboundFee, 100);
        assertEq(inboundNet, 9900);
        assertEq(outboundFee, 250);
        assertEq(outboundNet, 9750);

        FeeController.FeeSchedule memory schedule = fees.getFeeSchedule(ASSET_ID);
        assertEq(schedule.revision, 1);
        assertTrue(schedule.enabled);
        assertTrue(schedule.configured);
    }

    function test_minimumAndMaximumClampsApply() public {
        fees.setFeeSchedule(ASSET_ID, 100, 100, 25, 100);
        (uint256 minimumFee,) = fees.quoteInboundFee(ASSET_ID, 1000);
        (uint256 maximumFee,) = fees.quoteInboundFee(ASSET_ID, 100_000);
        assertEq(minimumFee, 25);
        assertEq(maximumFee, 100);
    }

    function test_zeroAmountQuoteIsZeroEvenWithMinimum() public {
        fees.setFeeSchedule(ASSET_ID, 100, 100, 25, 100);
        (uint256 fee, uint256 net) = fees.quoteInboundFee(ASSET_ID, 0);
        assertEq(fee, 0);
        assertEq(net, 0);
    }

    function testFuzz_quoteUsesFullRangeArithmetic(uint256 grossAmount, uint16 feeBps) public {
        feeBps = uint16(bound(feeBps, 0, 10_000));
        fees.setFeeSchedule(ASSET_ID, feeBps, feeBps, 0, 0);
        (uint256 quoted, uint256 net) = fees.quoteInboundFee(ASSET_ID, grossAmount);
        uint256 expected = grossAmount / 10_000 * feeBps + grossAmount % 10_000 * feeBps / 10_000;
        assertEq(quoted, expected);
        assertEq(net, grossAmount - expected);
    }

    function test_feeCannotExceedTransferAmount() public {
        fees.setFeeSchedule(ASSET_ID, 0, 0, 100, 0);
        vm.expectRevert(
            abi.encodeWithSelector(FeeController.FeeExceedsTransfer.selector, ASSET_ID, 100, 99)
        );
        fees.quoteInboundFee(ASSET_ID, 99);
    }

    function test_invalidSchedulesAreRejected() public {
        vm.expectRevert(FeeController.InvalidAssetId.selector);
        fees.setFeeSchedule(bytes32(0), 100, 100, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(FeeController.InvalidFeeBps.selector, 10_001));
        fees.setFeeSchedule(ASSET_ID, 10_001, 0, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(FeeController.InvalidFeeBps.selector, 10_001));
        fees.setFeeSchedule(ASSET_ID, 0, 10_001, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(FeeController.InvalidFeeBounds.selector, 101, 100));
        fees.setFeeSchedule(ASSET_ID, 0, 0, 101, 100);
    }

    function test_disableAndGuardianSuspensionBlockQuotes() public {
        fees.setFeeSchedule(ASSET_ID, 100, 100, 0, 0);
        fees.setFeeScheduleEnabled(ASSET_ID, false);
        vm.expectRevert(
            abi.encodeWithSelector(FeeController.FeeScheduleDisabled.selector, ASSET_ID)
        );
        fees.quoteInboundFee(ASSET_ID, 100);

        fees.setFeeScheduleEnabled(ASSET_ID, true);
        fees.suspendFeeSchedule(ASSET_ID);
        vm.expectRevert(
            abi.encodeWithSelector(FeeController.FeeScheduleDisabled.selector, ASSET_ID)
        );
        fees.quoteOutboundFee(ASSET_ID, 100);
    }

    function test_updatingSchedulePreservesStatusAndAdvancesRevision() public {
        fees.setFeeSchedule(ASSET_ID, 100, 100, 0, 0);
        fees.setFeeScheduleEnabled(ASSET_ID, false);
        fees.setFeeSchedule(ASSET_ID, 200, 300, 1, 50);
        FeeController.FeeSchedule memory schedule = fees.getFeeSchedule(ASSET_ID);
        assertEq(schedule.revision, 3);
        assertFalse(schedule.enabled);
        assertEq(schedule.inboundFeeBps, 200);
    }

    function test_unknownScheduleRevertsAndRemainingConfigurationIsRestricted() public {
        vm.expectRevert(
            abi.encodeWithSelector(FeeController.FeeScheduleNotConfigured.selector, ASSET_ID)
        );
        fees.getFeeSchedule(ASSET_ID);

        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, ASSET_ADMIN_ROLE
            )
        );
        fees.setFeeSchedule(ASSET_ID, 100, 100, 0, 0);
    }

    function test_treasuryRoleCanUpdateTreasury() public {
        fees.setTreasury(alice);
        assertEq(fees.treasury(), alice);

        vm.expectRevert(FeeController.InvalidTreasury.selector);
        fees.setTreasury(address(0));

        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, TREASURY_ROLE
            )
        );
        fees.setTreasury(bob);
    }
}
