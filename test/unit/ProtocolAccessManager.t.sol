// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, ProtocolAccessManager } from "../../src/access/ProtocolAccessManager.sol";
import { AccessManagedHarness, UnitTestBase } from "./helpers/UnitTestBase.sol";

contract ProtocolAccessManagerTest is UnitTestBase {
    event RoleGranted(bytes32 indexed role, address indexed account, address indexed sender);
    event RoleRevoked(bytes32 indexed role, address indexed account, address indexed sender);
    event RoleAdminChanged(
        bytes32 indexed role, bytes32 indexed previousAdminRole, bytes32 indexed newAdminRole
    );

    function test_constructorRejectsZeroAdmin() public {
        vm.expectRevert(ProtocolAccessManager.AccessManagerZeroAddress.selector);
        new ProtocolAccessManager(address(0));
    }

    function test_constructorGrantsAdministrativeRolesAndConfiguresAdmins() public view {
        assertTrue(access.hasRole(DEFAULT_ADMIN_ROLE, address(this)));
        assertTrue(access.hasRole(GOVERNOR_ROLE, address(this)));
        assertEq(access.getRoleAdmin(DEFAULT_ADMIN_ROLE), DEFAULT_ADMIN_ROLE);
        assertEq(access.getRoleAdmin(GOVERNOR_ROLE), DEFAULT_ADMIN_ROLE);
        assertEq(access.getRoleAdmin(GUARDIAN_ROLE), GOVERNOR_ROLE);
        assertEq(access.getRoleAdmin(ASSET_ADMIN_ROLE), GOVERNOR_ROLE);
        assertEq(access.getRoleAdmin(OPERATOR_ADMIN_ROLE), GOVERNOR_ROLE);
        assertEq(access.getRoleAdmin(BRIDGE_ROLE), GOVERNOR_ROLE);
        assertEq(access.getRoleAdmin(TREASURY_ROLE), GOVERNOR_ROLE);
        assertEq(access.getRoleAdmin(KEEPER_ROLE), GOVERNOR_ROLE);
    }

    function test_grantAndRevokeAreIdempotent() public {
        vm.expectEmit(true, true, true, true);
        emit RoleGranted(GUARDIAN_ROLE, alice, address(this));
        assertTrue(access.grantRole(GUARDIAN_ROLE, alice));
        assertFalse(access.grantRole(GUARDIAN_ROLE, alice));
        assertTrue(access.hasRole(GUARDIAN_ROLE, alice));

        vm.expectEmit(true, true, true, true);
        emit RoleRevoked(GUARDIAN_ROLE, alice, address(this));
        assertTrue(access.revokeRole(GUARDIAN_ROLE, alice));
        assertFalse(access.revokeRole(GUARDIAN_ROLE, alice));
        assertFalse(access.hasRole(GUARDIAN_ROLE, alice));
    }

    function test_grantRejectsZeroAccount() public {
        vm.expectRevert(ProtocolAccessManager.AccessManagerZeroAddress.selector);
        access.grantRole(GUARDIAN_ROLE, address(0));
    }

    function test_unauthorizedAccountCannotGrantOrRevoke() public {
        vm.startPrank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                ProtocolAccessManager.AccessManagerUnauthorized.selector, outsider, GOVERNOR_ROLE
            )
        );
        access.grantRole(GUARDIAN_ROLE, alice);

        vm.expectRevert(
            abi.encodeWithSelector(
                ProtocolAccessManager.AccessManagerUnauthorized.selector, outsider, GOVERNOR_ROLE
            )
        );
        access.revokeRole(GUARDIAN_ROLE, alice);
        vm.stopPrank();
    }

    function test_defaultAdminCanReplaceRoleAdministrator() public {
        bytes32 customRole = keccak256("CUSTOM_ROLE");
        bytes32 customAdmin = keccak256("CUSTOM_ADMIN_ROLE");

        vm.expectEmit(true, true, true, true);
        emit RoleAdminChanged(customRole, DEFAULT_ADMIN_ROLE, customAdmin);
        access.setRoleAdmin(customRole, customAdmin);
        access.grantRole(customAdmin, alice);

        vm.prank(alice);
        assertTrue(access.grantRole(customRole, bob));
        assertTrue(access.hasRole(customRole, bob));
    }

    function test_governorWithoutDefaultAdminCannotReplaceRoleAdministrator() public {
        _grant(GOVERNOR_ROLE, alice);
        bytes32 customRole = keccak256("CUSTOM_ROLE");

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ProtocolAccessManager.AccessManagerUnauthorized.selector, alice, DEFAULT_ADMIN_ROLE
            )
        );
        access.setRoleAdmin(customRole, GOVERNOR_ROLE);
    }

    function test_accountCanRenounceOwnRoleUsingBothOverloads() public {
        _grant(GUARDIAN_ROLE, alice);
        vm.prank(alice);
        assertTrue(access.renounceRole(GUARDIAN_ROLE));
        assertFalse(access.hasRole(GUARDIAN_ROLE, alice));

        _grant(GUARDIAN_ROLE, alice);
        vm.prank(alice);
        assertTrue(access.renounceRole(GUARDIAN_ROLE, alice));
        assertFalse(access.hasRole(GUARDIAN_ROLE, alice));
    }

    function test_accountCannotRenounceForAnotherAccount() public {
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ProtocolAccessManager.AccessManagerBadRenounce.selector, alice, bob
            )
        );
        access.renounceRole(GUARDIAN_ROLE, bob);
    }

    function test_checkRoleReturnsForMemberAndRevertsForNonMember() public {
        _grant(BRIDGE_ROLE, alice);
        access.checkRole(BRIDGE_ROLE, alice);

        vm.expectRevert(
            abi.encodeWithSelector(
                ProtocolAccessManager.AccessManagerUnauthorized.selector, bob, BRIDGE_ROLE
            )
        );
        access.checkRole(BRIDGE_ROLE, bob);
    }

    function test_accessManagedRejectsZeroAuthority() public {
        vm.expectRevert(
            abi.encodeWithSelector(AccessManaged.AccessManagedInvalidAuthority.selector, address(0))
        );
        new AccessManagedHarness(address(0));
    }

    function test_accessManagedExposesAuthorityAndEnforcesRole() public {
        AccessManagedHarness harness = new AccessManagedHarness(address(access));
        assertEq(harness.accessManager(), address(access));
        assertEq(address(harness.authorityInterface()), address(access));

        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, address(this), BRIDGE_ROLE
            )
        );
        harness.guarded(BRIDGE_ROLE);

        _grantToSelf(BRIDGE_ROLE);
        assertTrue(harness.guarded(BRIDGE_ROLE));
    }
}
