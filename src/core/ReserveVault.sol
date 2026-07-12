// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";
import { SafeTransferLib } from "../libraries/SafeTransferLib.sol";

/// @title ReserveVault
/// @notice Custodies canonical bridge assets and accounts for outstanding locked reserves.
contract ReserveVault is AccessManaged {
    using SafeTransferLib for address;

    struct AssetReserve {
        address token;
        bool depositsEnabled;
        bool withdrawalsEnabled;
        uint256 lockedBalance;
        uint256 cumulativeLocked;
        uint256 cumulativeReleased;
        uint256 cumulativeRefunded;
    }

    mapping(bytes32 assetId => AssetReserve reserve) private _reserves;
    mapping(bytes32 assetId => bool registered) public isAssetRegistered;
    mapping(address token => bytes32 assetId) public assetIdForToken;
    bytes32[] private _assetIds;
    uint256 private _entered;

    error ZeroAddress();
    error ZeroAmount();
    error InvalidAssetId();
    error AssetAlreadyRegistered(bytes32 assetId);
    error AssetNotRegistered(bytes32 assetId);
    error TokenAlreadyRegistered(address token, bytes32 assetId);
    error DepositsDisabled(bytes32 assetId);
    error WithdrawalsDisabled(bytes32 assetId);
    error InsufficientLockedBalance(bytes32 assetId, uint256 available, uint256 requested);
    error InsufficientSurplus(bytes32 assetId, uint256 available, uint256 requested);
    error UnsupportedTokenBehavior(address token, uint256 expectedDelta, uint256 actualDelta);
    error ReentrantCall();
    error IndexOutOfBounds(uint256 index, uint256 length);
    error OperationsUnchanged();

    event AssetRegistered(bytes32 indexed assetId, address indexed token);
    event AssetOperationsUpdated(
        bytes32 indexed assetId, bool depositsEnabled, bool withdrawalsEnabled
    );
    event ReserveLocked(
        bytes32 indexed assetId,
        address indexed token,
        address indexed account,
        uint256 amount,
        uint256 lockedBalance
    );
    event ReserveReleased(
        bytes32 indexed assetId,
        address indexed token,
        address indexed recipient,
        uint256 amount,
        uint256 lockedBalance
    );
    event ReserveRefunded(
        bytes32 indexed assetId,
        address indexed token,
        address indexed recipient,
        uint256 amount,
        uint256 lockedBalance
    );
    event SurplusWithdrawn(
        bytes32 indexed assetId, address indexed token, address indexed recipient, uint256 amount
    );

    modifier nonReentrant() {
        if (_entered != 0) revert ReentrantCall();
        _entered = 1;
        _;
        _entered = 0;
    }

    constructor(address authority_) AccessManaged(authority_) { }

    // -------------------------------------------------------------------------
    // Asset administration
    // -------------------------------------------------------------------------

    function registerAsset(bytes32 assetId, address token) external onlyRole(Roles.ASSET_ADMIN) {
        if (assetId == bytes32(0)) revert InvalidAssetId();
        if (token == address(0) || token.code.length == 0) revert ZeroAddress();
        if (isAssetRegistered[assetId]) revert AssetAlreadyRegistered(assetId);
        bytes32 existingAssetId = assetIdForToken[token];
        if (existingAssetId != bytes32(0)) {
            revert TokenAlreadyRegistered(token, existingAssetId);
        }

        isAssetRegistered[assetId] = true;
        assetIdForToken[token] = assetId;
        _assetIds.push(assetId);
        _reserves[assetId] = AssetReserve({
            token: token,
            depositsEnabled: true,
            withdrawalsEnabled: true,
            lockedBalance: 0,
            cumulativeLocked: 0,
            cumulativeReleased: 0,
            cumulativeRefunded: 0
        });
        emit AssetRegistered(assetId, token);
    }

    function setAssetOperations(bytes32 assetId, bool depositsEnabled, bool withdrawalsEnabled)
        external
        onlyRole(Roles.ASSET_ADMIN)
    {
        AssetReserve storage reserve = _registeredReserve(assetId);
        if (
            reserve.depositsEnabled == depositsEnabled
                && reserve.withdrawalsEnabled == withdrawalsEnabled
        ) revert OperationsUnchanged();

        reserve.depositsEnabled = depositsEnabled;
        reserve.withdrawalsEnabled = withdrawalsEnabled;
        emit AssetOperationsUpdated(assetId, depositsEnabled, withdrawalsEnabled);
    }

    /// @notice Immediately disables both vault operations for an asset.
    function pauseAsset(bytes32 assetId) external onlyRole(Roles.GUARDIAN) {
        AssetReserve storage reserve = _registeredReserve(assetId);
        if (!reserve.depositsEnabled && !reserve.withdrawalsEnabled) revert OperationsUnchanged();
        reserve.depositsEnabled = false;
        reserve.withdrawalsEnabled = false;
        emit AssetOperationsUpdated(assetId, false, false);
    }

    // -------------------------------------------------------------------------
    // Bridge operations
    // -------------------------------------------------------------------------

    function lockFrom(bytes32 assetId, address account, uint256 amount)
        external
        onlyRole(Roles.BRIDGE)
        nonReentrant
    {
        if (account == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        AssetReserve storage reserve = _registeredReserve(assetId);
        if (!reserve.depositsEnabled) revert DepositsDisabled(assetId);

        address token = reserve.token;
        uint256 beforeBalance = token.safeBalanceOf(address(this));
        token.safeTransferFrom(account, address(this), amount);
        uint256 afterBalance = token.safeBalanceOf(address(this));
        uint256 received = afterBalance >= beforeBalance ? afterBalance - beforeBalance : 0;
        if (received != amount) revert UnsupportedTokenBehavior(token, amount, received);

        reserve.lockedBalance += amount;
        reserve.cumulativeLocked += amount;
        emit ReserveLocked(assetId, token, account, amount, reserve.lockedBalance);
    }

    function release(bytes32 assetId, address recipient, uint256 amount)
        external
        onlyRole(Roles.BRIDGE)
        nonReentrant
    {
        AssetReserve storage reserve = _prepareWithdrawal(assetId, recipient, amount);
        reserve.cumulativeReleased += amount;
        _transferOut(reserve, recipient, amount);
        emit ReserveReleased(assetId, reserve.token, recipient, amount, reserve.lockedBalance);
    }

    function refund(bytes32 assetId, address recipient, uint256 amount)
        external
        onlyRole(Roles.BRIDGE)
        nonReentrant
    {
        AssetReserve storage reserve = _prepareWithdrawal(assetId, recipient, amount);
        reserve.cumulativeRefunded += amount;
        _transferOut(reserve, recipient, amount);
        emit ReserveRefunded(assetId, reserve.token, recipient, amount, reserve.lockedBalance);
    }

    /// @notice Withdraws only tokens held above the outstanding locked obligation.
    function withdrawSurplus(bytes32 assetId, address recipient, uint256 amount)
        external
        onlyRole(Roles.GOVERNOR)
        nonReentrant
    {
        if (recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        AssetReserve storage reserve = _registeredReserve(assetId);
        uint256 available = _surplus(reserve);
        if (amount > available) revert InsufficientSurplus(assetId, available, amount);

        _transferExact(reserve.token, recipient, amount);
        emit SurplusWithdrawn(assetId, reserve.token, recipient, amount);
    }

    // -------------------------------------------------------------------------
    // Views and internals
    // -------------------------------------------------------------------------

    function getReserve(bytes32 assetId) external view returns (AssetReserve memory) {
        return _registeredReserve(assetId);
    }

    function surplusOf(bytes32 assetId) external view returns (uint256) {
        return _surplus(_registeredReserve(assetId));
    }

    function registeredAssetCount() external view returns (uint256) {
        return _assetIds.length;
    }

    function registeredAssetAt(uint256 index) external view returns (bytes32) {
        uint256 length = _assetIds.length;
        if (index >= length) revert IndexOutOfBounds(index, length);
        return _assetIds[index];
    }

    function _prepareWithdrawal(bytes32 assetId, address recipient, uint256 amount)
        internal
        returns (AssetReserve storage reserve)
    {
        if (recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        reserve = _registeredReserve(assetId);
        if (!reserve.withdrawalsEnabled) revert WithdrawalsDisabled(assetId);
        uint256 available = reserve.lockedBalance;
        if (amount > available) {
            revert InsufficientLockedBalance(assetId, available, amount);
        }
        reserve.lockedBalance = available - amount;
    }

    function _transferOut(AssetReserve storage reserve, address recipient, uint256 amount)
        internal
    {
        _transferExact(reserve.token, recipient, amount);
    }

    function _transferExact(address token, address recipient, uint256 amount) internal {
        uint256 beforeBalance = token.safeBalanceOf(address(this));
        uint256 beforeRecipientBalance = token.safeBalanceOf(recipient);
        token.safeTransfer(recipient, amount);
        uint256 afterBalance = token.safeBalanceOf(address(this));
        uint256 afterRecipientBalance = token.safeBalanceOf(recipient);
        uint256 spent = beforeBalance >= afterBalance ? beforeBalance - afterBalance : 0;
        uint256 received = afterRecipientBalance >= beforeRecipientBalance
            ? afterRecipientBalance - beforeRecipientBalance
            : 0;
        if (spent != amount || received != amount) {
            revert UnsupportedTokenBehavior(token, amount, received);
        }
    }

    function _surplus(AssetReserve storage reserve) internal view returns (uint256) {
        uint256 balance = reserve.token.safeBalanceOf(address(this));
        uint256 obligation = reserve.lockedBalance;
        return balance > obligation ? balance - obligation : 0;
    }

    function _registeredReserve(bytes32 assetId)
        internal
        view
        returns (AssetReserve storage reserve)
    {
        if (!isAssetRegistered[assetId]) revert AssetNotRegistered(assetId);
        return _reserves[assetId];
    }
}
