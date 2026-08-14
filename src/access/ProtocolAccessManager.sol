// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title Roles
/// @notice Canonical role identifiers shared by every Ardent Bridge component.
library Roles {
    bytes32 internal constant DEFAULT_ADMIN_ROLE = bytes32(0);

    bytes32 internal constant GOVERNOR = keccak256("GOVERNOR_ROLE");
    bytes32 internal constant GUARDIAN = keccak256("GUARDIAN_ROLE");
    bytes32 internal constant ASSET_ADMIN = keccak256("ASSET_ADMIN_ROLE");
    bytes32 internal constant OPERATOR_ADMIN = keccak256("OPERATOR_ADMIN_ROLE");
    bytes32 internal constant BRIDGE = keccak256("BRIDGE_ROLE");
    bytes32 internal constant TREASURY = keccak256("TREASURY_ROLE");
    bytes32 internal constant KEEPER = keccak256("KEEPER_ROLE");

    // Descriptive aliases make integrations that suffix role constants explicit
    // without creating a second role namespace.
    bytes32 internal constant GOVERNOR_ROLE = GOVERNOR;
    bytes32 internal constant GUARDIAN_ROLE = GUARDIAN;
    bytes32 internal constant ASSET_ADMIN_ROLE = ASSET_ADMIN;
    bytes32 internal constant OPERATOR_ADMIN_ROLE = OPERATOR_ADMIN;
    bytes32 internal constant BRIDGE_ROLE = BRIDGE;
    bytes32 internal constant TREASURY_ROLE = TREASURY;
    bytes32 internal constant KEEPER_ROLE = KEEPER;
}

/// @title IProtocolAccessManager
/// @notice Minimal authorization surface consumed by protocol components.
interface IProtocolAccessManager {
    function hasRole(bytes32 role, address account) external view returns (bool);

    function getRoleAdmin(bytes32 role) external view returns (bytes32);
}

/// @title ProtocolAccessManager
/// @notice Central role registry for the bridge's modular contracts.
/// @dev Roles are administered by other roles. Unknown roles default to the
///      DEFAULT_ADMIN_ROLE, matching the conventional access-control model.
contract ProtocolAccessManager is IProtocolAccessManager {
    error AccessManagerZeroAddress();
    error AccessManagerUnauthorized(address account, bytes32 requiredRole);
    error AccessManagerBadRenounce(address caller, address account);

    event RoleAdminChanged(
        bytes32 indexed role, bytes32 indexed previousAdminRole, bytes32 indexed newAdminRole
    );
    event RoleGranted(bytes32 indexed role, address indexed account, address indexed sender);
    event RoleRevoked(bytes32 indexed role, address indexed account, address indexed sender);

    mapping(bytes32 role => mapping(address account => bool granted)) private _roles;
    mapping(bytes32 role => bytes32 adminRole) private _roleAdmins;

    modifier onlyRole(bytes32 role) {
        _checkRole(role, msg.sender);
        _;
    }

    /// @param initialAdmin Account that receives both default administration
    ///        and day-to-day governance authority.
    constructor(address initialAdmin) {
        if (initialAdmin == address(0)) revert AccessManagerZeroAddress();

        _roleAdmins[Roles.DEFAULT_ADMIN_ROLE] = Roles.DEFAULT_ADMIN_ROLE;
        _roleAdmins[Roles.GOVERNOR] = Roles.DEFAULT_ADMIN_ROLE;
        _roleAdmins[Roles.GUARDIAN] = Roles.GOVERNOR;
        _roleAdmins[Roles.ASSET_ADMIN] = Roles.GOVERNOR;
        _roleAdmins[Roles.OPERATOR_ADMIN] = Roles.GOVERNOR;
        _roleAdmins[Roles.BRIDGE] = Roles.GOVERNOR;
        _roleAdmins[Roles.TREASURY] = Roles.GOVERNOR;
        _roleAdmins[Roles.KEEPER] = Roles.GOVERNOR;

        _grantRole(Roles.DEFAULT_ADMIN_ROLE, initialAdmin);
        _grantRole(Roles.GOVERNOR, initialAdmin);
    }

    /// @inheritdoc IProtocolAccessManager
    function hasRole(bytes32 role, address account) public view returns (bool) {
        return _roles[role][account];
    }

    /// @notice Reverts unless `account` has `role`.
    function checkRole(bytes32 role, address account) external view {
        _checkRole(role, account);
    }

    /// @inheritdoc IProtocolAccessManager
    function getRoleAdmin(bytes32 role) public view returns (bytes32) {
        return _roleAdmins[role];
    }

    /// @notice Grants `role` to `account`.
    /// @return changed True when membership changed, false when already granted.
    function grantRole(bytes32 role, address account)
        external
        onlyRole(getRoleAdmin(role))
        returns (bool changed)
    {
        if (account == address(0)) revert AccessManagerZeroAddress();
        return _grantRole(role, account);
    }

    /// @notice Revokes `role` from `account`.
    /// @return changed True when membership changed, false when already absent.
    function revokeRole(bytes32 role, address account)
        external
        onlyRole(getRoleAdmin(role))
        returns (bool changed)
    {
        return _revokeRole(role, account);
    }

    /// @notice Lets an account remove one of its own roles.
    function renounceRole(bytes32 role, address account) public returns (bool changed) {
        if (account != msg.sender) revert AccessManagerBadRenounce(msg.sender, account);
        return _revokeRole(role, account);
    }

    /// @notice Convenience overload for callers renouncing their own role.
    function renounceRole(bytes32 role) external returns (bool changed) {
        return renounceRole(role, msg.sender);
    }

    /// @notice Changes the role that administers `role`.
    /// @dev Restricted to the default administrator so a governor cannot
    ///      silently expand its own privilege-management perimeter.
    function setRoleAdmin(bytes32 role, bytes32 newAdminRole)
        external
        onlyRole(Roles.DEFAULT_ADMIN_ROLE)
    {
        bytes32 previousAdminRole = getRoleAdmin(role);
        if (previousAdminRole == newAdminRole) return;

        _roleAdmins[role] = newAdminRole;
        emit RoleAdminChanged(role, previousAdminRole, newAdminRole);
    }

    function _checkRole(bytes32 role, address account) internal view {
        if (!hasRole(role, account)) revert AccessManagerUnauthorized(account, role);
    }

    function _grantRole(bytes32 role, address account) internal returns (bool changed) {
        if (_roles[role][account]) return false;

        _roles[role][account] = true;
        emit RoleGranted(role, account, msg.sender);
        return true;
    }

    function _revokeRole(bytes32 role, address account) internal returns (bool changed) {
        if (!_roles[role][account]) return false;

        _roles[role][account] = false;
        emit RoleRevoked(role, account, msg.sender);
        return true;
    }
}

/// @title AccessManaged
/// @notice Base contract for modules authorized by ProtocolAccessManager.
abstract contract AccessManaged {
    error AccessManagedInvalidAuthority(address authority);
    error AccessManagedUnauthorized(address account, bytes32 requiredRole);

    IProtocolAccessManager public immutable authority;

    constructor(address authority_) {
        if (authority_ == address(0)) revert AccessManagedInvalidAuthority(authority_);
        authority = IProtocolAccessManager(authority_);
    }

    modifier onlyRole(bytes32 role) {
        _checkRole(role, msg.sender);
        _;
    }

    /// @notice Address-form alias useful for generic deployment tooling.
    function accessManager() public view returns (address) {
        return address(authority);
    }

    function _checkRole(bytes32 role, address account) internal view virtual {
        if (!authority.hasRole(role, account)) revert AccessManagedUnauthorized(account, role);
    }
}
