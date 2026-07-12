// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged } from "../../src/access/ProtocolAccessManager.sol";
import { ArdentWrappedAsset } from "../../src/tokens/ArdentWrappedAsset.sol";
import { WrappedAssetFactory } from "../../src/tokens/WrappedAssetFactory.sol";
import { UnitTestBase } from "./helpers/UnitTestBase.sol";

contract WrappedAssetTest is UnitTestBase {
    bytes32 internal constant ASSET_ID = keccak256("ARDENT_USD");
    uint256 internal constant OWNER_KEY = 0xA11CE;

    ArdentWrappedAsset internal token;
    WrappedAssetFactory internal factory;

    function setUp() public override {
        super.setUp();
        _grantToSelf(BRIDGE_ROLE);
        _grantToSelf(GUARDIAN_ROLE);
        _grantToSelf(ASSET_ADMIN_ROLE);
        token = new ArdentWrappedAsset(address(access), ASSET_ID, "Ardent USD", "aUSD", 6);
        factory = new WrappedAssetFactory(address(access));
    }

    function test_constructorStoresMetadataAndDomain() public view {
        assertEq(token.name(), "Ardent USD");
        assertEq(token.symbol(), "aUSD");
        assertEq(token.decimals(), 6);
        assertEq(token.assetId(), ASSET_ID);
        assertEq(token.totalSupply(), 0);
        assertTrue(token.DOMAIN_SEPARATOR() != bytes32(0));
    }

    function test_constructorRejectsInvalidAssetAndMetadata() public {
        vm.expectRevert(ArdentWrappedAsset.WrappedAssetInvalidAssetId.selector);
        new ArdentWrappedAsset(address(access), bytes32(0), "Ardent", "ARD", 18);

        vm.expectRevert(ArdentWrappedAsset.WrappedAssetInvalidMetadata.selector);
        new ArdentWrappedAsset(address(access), ASSET_ID, "", "ARD", 18);

        vm.expectRevert(ArdentWrappedAsset.WrappedAssetInvalidMetadata.selector);
        new ArdentWrappedAsset(address(access), ASSET_ID, "Ardent", "", 18);
    }

    function test_bridgeCanMintAndBurn() public {
        token.mint(alice, 1000 ether);
        assertEq(token.totalSupply(), 1000 ether);
        assertEq(token.balanceOf(alice), 1000 ether);

        token.burnFromBridge(alice, 400 ether);
        assertEq(token.totalSupply(), 600 ether);
        assertEq(token.balanceOf(alice), 600 ether);
    }

    function test_nonBridgeCannotMintOrBurn() public {
        vm.startPrank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, BRIDGE_ROLE
            )
        );
        token.mint(alice, 1);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, BRIDGE_ROLE
            )
        );
        token.burnFromBridge(alice, 1);
        vm.stopPrank();
    }

    function test_mintAndBurnValidateAccountsAndBalance() public {
        vm.expectRevert(
            abi.encodeWithSelector(ArdentWrappedAsset.ERC20InvalidReceiver.selector, address(0))
        );
        token.mint(address(0), 1);

        vm.expectRevert(
            abi.encodeWithSelector(ArdentWrappedAsset.ERC20InvalidSender.selector, address(0))
        );
        token.burnFromBridge(address(0), 1);

        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentWrappedAsset.ERC20InsufficientBalance.selector, alice, 0, 1
            )
        );
        token.burnFromBridge(alice, 1);
    }

    function testFuzz_transferMovesBalance(uint128 amount) public {
        token.mint(alice, amount);
        vm.prank(alice);
        assertTrue(token.transfer(bob, amount));
        assertEq(token.balanceOf(alice), 0);
        assertEq(token.balanceOf(bob), amount);
    }

    function test_allowanceHelpersAndTransferFrom() public {
        token.mint(alice, 1000);
        vm.startPrank(alice);
        token.approve(bob, 400);
        token.increaseAllowance(bob, 100);
        token.decreaseAllowance(bob, 50);
        vm.stopPrank();
        assertEq(token.allowance(alice, bob), 450);

        vm.prank(bob);
        assertTrue(token.transferFrom(alice, bob, 125));
        assertEq(token.allowance(alice, bob), 325);
        assertEq(token.balanceOf(bob), 125);
    }

    function test_infiniteAllowanceIsNotDecremented() public {
        token.mint(alice, 500);
        vm.prank(alice);
        token.approve(bob, type(uint256).max);
        vm.prank(bob);
        token.transferFrom(alice, bob, 500);
        assertEq(token.allowance(alice, bob), type(uint256).max);
    }

    function test_transferAndAllowanceFailuresUseSpecificErrors() public {
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentWrappedAsset.ERC20InsufficientBalance.selector, alice, 0, 1
            )
        );
        token.transfer(bob, 1);

        token.mint(alice, 10);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(ArdentWrappedAsset.ERC20InvalidReceiver.selector, address(0))
        );
        token.transfer(address(0), 1);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ArdentWrappedAsset.ERC20InsufficientAllowance.selector, bob, 0, 1
            )
        );
        token.decreaseAllowance(bob, 1);
    }

    function test_guardianPauseBlocksMovementAndIssuanceUntilUnpaused() public {
        token.mint(alice, 10);
        token.pause();
        assertTrue(token.paused());

        vm.prank(alice);
        vm.expectRevert(ArdentWrappedAsset.WrappedAssetPaused.selector);
        token.transfer(bob, 1);
        vm.expectRevert(ArdentWrappedAsset.WrappedAssetPaused.selector);
        token.mint(alice, 1);
        vm.expectRevert(ArdentWrappedAsset.WrappedAssetPaused.selector);
        token.burnFromBridge(alice, 1);

        token.unpause();
        vm.prank(alice);
        token.transfer(bob, 1);
        assertEq(token.balanceOf(bob), 1);
    }

    function test_pauseTransitionsAndPermissions() public {
        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, GUARDIAN_ROLE
            )
        );
        token.pause();

        token.pause();
        vm.expectRevert(ArdentWrappedAsset.WrappedAssetPaused.selector);
        token.pause();
        token.unpause();
        vm.expectRevert(ArdentWrappedAsset.WrappedAssetNotPaused.selector);
        token.unpause();
    }

    function test_guardianWithoutGovernorCannotUnpause() public {
        _grant(GUARDIAN_ROLE, alice);
        token.pause();

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, alice, GOVERNOR_ROLE
            )
        );
        token.unpause();
        assertTrue(token.paused());
    }

    function testFuzz_permitSetsAllowanceAndAdvancesNonce(uint128 value) public {
        address owner = vm.addr(OWNER_KEY);
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(owner, bob, value, deadline, OWNER_KEY);

        token.permit(owner, bob, value, deadline, v, r, s);
        assertEq(token.allowance(owner, bob), value);
        assertEq(token.nonces(owner), 1);
    }

    function test_permitRejectsExpiredSignature() public {
        address owner = vm.addr(OWNER_KEY);
        uint256 deadline = block.timestamp - 1;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(owner, bob, 100, deadline, OWNER_KEY);

        vm.expectRevert(
            abi.encodeWithSelector(ArdentWrappedAsset.ERC20PermitExpired.selector, deadline)
        );
        token.permit(owner, bob, 100, deadline, v, r, s);
    }

    function test_permitCannotBeReused() public {
        address owner = vm.addr(OWNER_KEY);
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(owner, bob, 100, deadline, OWNER_KEY);
        token.permit(owner, bob, 100, deadline, v, r, s);

        vm.expectPartialRevert(ArdentWrappedAsset.ERC20InvalidPermitSigner.selector);
        token.permit(owner, bob, 100, deadline, v, r, s);
    }

    function test_permitRejectsSignatureFromDifferentKey() public {
        address owner = vm.addr(OWNER_KEY);
        uint256 deadline = block.timestamp + 1 days;
        (uint8 v, bytes32 r, bytes32 s) = _signPermit(owner, bob, 100, deadline, 0xB0B);

        vm.expectPartialRevert(ArdentWrappedAsset.ERC20InvalidPermitSigner.selector);
        token.permit(owner, bob, 100, deadline, v, r, s);
    }

    function test_factoryDeploysAtPredictedAddressAndIndexesAsset() public {
        address predicted = factory.predictWrappedAssetAddress(ASSET_ID, "Factory USD", "fUSD", 18);
        address deployed = factory.deployWrappedAsset(ASSET_ID, "Factory USD", "fUSD", 18);

        assertEq(deployed, predicted);
        assertEq(factory.wrappedAssetFor(ASSET_ID), deployed);
        assertEq(factory.assetIdFor(deployed), ASSET_ID);
        assertTrue(factory.isWrappedAsset(deployed));
        assertFalse(factory.isWrappedAsset(alice));
        assertEq(ArdentWrappedAsset(deployed).accessManager(), address(access));
    }

    function test_factoryCreateAliasDeploysAsset() public {
        bytes32 secondId = keccak256("ARDENT_ETH");
        address deployed = factory.createWrappedAsset(secondId, "Ardent ETH", "aETH", 18);
        assertEq(factory.wrappedAssetFor(secondId), deployed);
    }

    function test_factoryRejectsDuplicateAssetAndUnauthorizedCaller() public {
        address deployed = factory.deployWrappedAsset(ASSET_ID, "Factory USD", "fUSD", 18);
        vm.expectRevert(
            abi.encodeWithSelector(
                WrappedAssetFactory.WrappedAssetAlreadyExists.selector, ASSET_ID, deployed
            )
        );
        factory.deployWrappedAsset(ASSET_ID, "Factory USD 2", "fUSD2", 6);

        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, ASSET_ADMIN_ROLE
            )
        );
        factory.deployWrappedAsset(keccak256("OTHER"), "Other", "OTH", 18);
    }

    function _signPermit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint256 signerKey
    ) internal view returns (uint8 v, bytes32 r, bytes32 s) {
        bytes32 structHash = keccak256(
            abi.encode(
                token.PERMIT_TYPEHASH(), owner, spender, value, token.nonces(owner), deadline
            )
        );
        bytes32 digest =
            keccak256(abi.encodePacked("\x19\x01", token.DOMAIN_SEPARATOR(), structHash));
        return vm.sign(signerKey, digest);
    }
}
