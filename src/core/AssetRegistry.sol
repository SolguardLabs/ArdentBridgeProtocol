// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";
import { BridgeTypes } from "../types/BridgeTypes.sol";

/// @title AssetRegistry
/// @notice Canonical catalogue of assets and remote routes supported by the bridge.
contract AssetRegistry is AccessManaged {
    struct AssetEntry {
        BridgeTypes.AssetConfig config;
        uint64 revision;
        bool registered;
    }

    error InvalidAssetId();
    error AssetAlreadyRegistered(bytes32 assetId);
    error AssetNotRegistered(bytes32 assetId);
    error InvalidTokenConfiguration(BridgeTypes.AssetMode mode);
    error InvalidRemoteRoute(bytes32 originDomain, bytes32 remoteAsset);
    error UnsupportedDecimals(uint8 decimals);
    error ImmutableAssetConfiguration(bytes32 assetId);
    error InvalidTransferBounds(uint128 minimum, uint128 maximum);
    error TokenAssignedToAnotherAsset(address token, bytes32 assignedAssetId);
    error RouteAssignedToAnotherAsset(
        bytes32 originDomain, bytes32 remoteAsset, bytes32 assignedAssetId
    );
    error InboundTransfersDisabled(bytes32 assetId);
    error OutboundTransfersDisabled(bytes32 assetId);
    error TransferAmountOutOfBounds(
        bytes32 assetId, uint256 amount, uint128 minimum, uint128 maximum
    );
    error RemoteRouteMismatch(
        bytes32 assetId,
        bytes32 expectedDomain,
        bytes32 suppliedDomain,
        bytes32 expectedAsset,
        bytes32 suppliedAsset
    );
    error RevisionOverflow(bytes32 assetId);

    event AssetRegistered(
        bytes32 indexed assetId,
        address indexed localToken,
        address indexed wrappedToken,
        bytes32 originDomain,
        bytes32 remoteAsset,
        BridgeTypes.AssetMode mode,
        uint64 revision
    );
    event AssetConfigurationUpdated(
        bytes32 indexed assetId, uint64 indexed revision, bytes32 configurationHash
    );
    event AssetDirectionsUpdated(
        bytes32 indexed assetId, bool inboundEnabled, bool outboundEnabled, uint64 revision
    );
    event TransferBoundsUpdated(
        bytes32 indexed assetId, uint128 minimum, uint128 maximum, uint64 revision
    );

    uint8 public constant MAX_SUPPORTED_DECIMALS = 36;

    mapping(bytes32 assetId => AssetEntry entry) private _entries;
    mapping(address token => bytes32 assetId) private _assetByToken;
    mapping(bytes32 routeKey => bytes32 assetId) private _assetByRoute;

    bytes32[] private _assetIds;

    constructor(address authority_) AccessManaged(authority_) { }

    /// @notice Adds a new asset and reserves its token addresses and remote route.
    function registerAsset(bytes32 assetId, BridgeTypes.AssetConfig calldata config)
        external
        onlyRole(Roles.ASSET_ADMIN)
    {
        if (assetId == bytes32(0)) revert InvalidAssetId();
        if (_entries[assetId].registered) revert AssetAlreadyRegistered(assetId);

        _validateConfiguration(config);
        _assertTokensAvailable(assetId, config.localToken, config.wrappedToken);
        _assertRouteAvailable(assetId, config.originDomain, config.remoteAsset);

        AssetEntry storage entry = _entries[assetId];
        entry.config = config;
        entry.revision = 1;
        entry.registered = true;

        _claimTokens(assetId, config.localToken, config.wrappedToken);
        _assetByRoute[_routeKey(config.originDomain, config.remoteAsset)] = assetId;
        _assetIds.push(assetId);

        emit AssetRegistered(
            assetId,
            config.localToken,
            config.wrappedToken,
            config.originDomain,
            config.remoteAsset,
            config.mode,
            1
        );
        emit AssetConfigurationUpdated(assetId, 1, _configurationHash(config));
    }

    /// @notice Replaces every configurable field of a registered asset atomically.
    function updateAsset(bytes32 assetId, BridgeTypes.AssetConfig calldata config)
        external
        onlyRole(Roles.ASSET_ADMIN)
    {
        _replaceConfiguration(assetId, config);
    }

    /// @notice Enables or disables inbound and outbound processing independently.
    function setAssetDirections(bytes32 assetId, bool inboundEnabled, bool outboundEnabled)
        external
        onlyRole(Roles.ASSET_ADMIN)
    {
        AssetEntry storage entry = _requireEntry(assetId);
        BridgeTypes.AssetConfig memory next = entry.config;
        next.inboundEnabled = inboundEnabled;
        next.outboundEnabled = outboundEnabled;

        uint64 revision = _replaceConfiguration(assetId, next);
        emit AssetDirectionsUpdated(assetId, inboundEnabled, outboundEnabled, revision);
    }

    /// @notice Emergency switch that disables both transfer directions.
    function suspendAsset(bytes32 assetId) external onlyRole(Roles.GUARDIAN) {
        AssetEntry storage entry = _requireEntry(assetId);
        BridgeTypes.AssetConfig memory next = entry.config;
        next.inboundEnabled = false;
        next.outboundEnabled = false;

        uint64 revision = _replaceConfiguration(assetId, next);
        emit AssetDirectionsUpdated(assetId, false, false, revision);
    }

    /// @notice Changes the accepted inclusive transfer interval.
    function setTransferBounds(bytes32 assetId, uint128 minimum, uint128 maximum)
        external
        onlyRole(Roles.ASSET_ADMIN)
    {
        AssetEntry storage entry = _requireEntry(assetId);
        BridgeTypes.AssetConfig memory next = entry.config;
        next.minTransfer = minimum;
        next.maxTransfer = maximum;

        uint64 revision = _replaceConfiguration(assetId, next);
        emit TransferBoundsUpdated(assetId, minimum, maximum, revision);
    }

    /// @notice Validates a fully specified inbound route and returns its settlement token.
    function validateInbound(
        bytes32 assetId,
        bytes32 originDomain,
        bytes32 remoteAsset,
        uint256 amount
    ) external view returns (address settlementToken) {
        AssetEntry storage entry = _requireEntry(assetId);
        BridgeTypes.AssetConfig storage config = entry.config;
        if (!config.inboundEnabled) revert InboundTransfersDisabled(assetId);
        _validateRoute(assetId, config, originDomain, remoteAsset);
        _validateAmount(assetId, config, amount);
        return _settlementToken(config);
    }

    /// @notice Validates an outbound transfer and its destination domain.
    function validateOutbound(bytes32 assetId, bytes32 destinationDomain, uint256 amount)
        external
        view
        returns (address settlementToken, bytes32 remoteAsset)
    {
        AssetEntry storage entry = _requireEntry(assetId);
        BridgeTypes.AssetConfig storage config = entry.config;
        if (!config.outboundEnabled) revert OutboundTransfersDisabled(assetId);
        if (destinationDomain != config.originDomain) {
            revert RemoteRouteMismatch(
                assetId,
                config.originDomain,
                destinationDomain,
                config.remoteAsset,
                config.remoteAsset
            );
        }
        _validateAmount(assetId, config, amount);
        return (_settlementToken(config), config.remoteAsset);
    }

    function getAsset(bytes32 assetId) external view returns (BridgeTypes.AssetConfig memory) {
        return _requireEntry(assetId).config;
    }

    function isRegistered(bytes32 assetId) external view returns (bool) {
        return _entries[assetId].registered;
    }

    function assetForToken(address token) external view returns (bytes32) {
        return _assetByToken[token];
    }

    function assetForRoute(bytes32 originDomain, bytes32 remoteAsset)
        external
        view
        returns (bytes32)
    {
        return _assetByRoute[_routeKey(originDomain, remoteAsset)];
    }

    function assetCount() external view returns (uint256) {
        return _assetIds.length;
    }

    function assetIdAt(uint256 index) external view returns (bytes32) {
        return _assetIds[index];
    }

    function _replaceConfiguration(bytes32 assetId, BridgeTypes.AssetConfig memory next)
        internal
        returns (uint64 revision)
    {
        AssetEntry storage entry = _requireEntry(assetId);
        BridgeTypes.AssetConfig memory previous = entry.config;
        if (
            next.localToken != previous.localToken || next.wrappedToken != previous.wrappedToken
                || next.mode != previous.mode || next.decimals != previous.decimals
        ) revert ImmutableAssetConfiguration(assetId);
        _validateConfiguration(next);
        _assertTokensAvailable(assetId, next.localToken, next.wrappedToken);
        _assertRouteAvailable(assetId, next.originDomain, next.remoteAsset);

        _releaseTokens(assetId, previous.localToken, previous.wrappedToken);
        delete _assetByRoute[_routeKey(previous.originDomain, previous.remoteAsset)];

        _claimTokens(assetId, next.localToken, next.wrappedToken);
        _assetByRoute[_routeKey(next.originDomain, next.remoteAsset)] = assetId;
        entry.config = next;
        revision = _nextRevision(assetId, entry.revision);
        entry.revision = revision;

        emit AssetConfigurationUpdated(assetId, revision, _configurationHash(next));
    }

    function _requireEntry(bytes32 assetId) internal view returns (AssetEntry storage entry) {
        entry = _entries[assetId];
        if (!entry.registered) revert AssetNotRegistered(assetId);
    }

    function _validateConfiguration(BridgeTypes.AssetConfig memory config) internal pure {
        if (config.originDomain == bytes32(0) || config.remoteAsset == bytes32(0)) {
            revert InvalidRemoteRoute(config.originDomain, config.remoteAsset);
        }
        if (config.decimals > MAX_SUPPORTED_DECIMALS) {
            revert UnsupportedDecimals(config.decimals);
        }
        if (config.minTransfer == 0 || config.maxTransfer < config.minTransfer) {
            revert InvalidTransferBounds(config.minTransfer, config.maxTransfer);
        }
        if (config.mode == BridgeTypes.AssetMode.MintBurn) {
            if (config.wrappedToken == address(0)) {
                revert InvalidTokenConfiguration(config.mode);
            }
        } else if (config.localToken == address(0)) {
            revert InvalidTokenConfiguration(config.mode);
        }
    }

    function _validateRoute(
        bytes32 assetId,
        BridgeTypes.AssetConfig storage config,
        bytes32 suppliedDomain,
        bytes32 suppliedAsset
    ) internal view {
        if (suppliedDomain != config.originDomain || suppliedAsset != config.remoteAsset) {
            revert RemoteRouteMismatch(
                assetId, config.originDomain, suppliedDomain, config.remoteAsset, suppliedAsset
            );
        }
    }

    function _validateAmount(
        bytes32 assetId,
        BridgeTypes.AssetConfig storage config,
        uint256 amount
    ) internal view {
        if (amount < config.minTransfer || amount > config.maxTransfer) {
            revert TransferAmountOutOfBounds(
                assetId, amount, config.minTransfer, config.maxTransfer
            );
        }
    }

    function _assertTokensAvailable(bytes32 assetId, address localToken, address wrappedToken)
        internal
        view
    {
        _assertTokenAvailable(assetId, localToken);
        _assertTokenAvailable(assetId, wrappedToken);
    }

    function _assertTokenAvailable(bytes32 assetId, address token) internal view {
        if (token == address(0)) return;
        bytes32 assignedAssetId = _assetByToken[token];
        if (assignedAssetId != bytes32(0) && assignedAssetId != assetId) {
            revert TokenAssignedToAnotherAsset(token, assignedAssetId);
        }
    }

    function _assertRouteAvailable(bytes32 assetId, bytes32 originDomain, bytes32 remoteAsset)
        internal
        view
    {
        bytes32 assignedAssetId = _assetByRoute[_routeKey(originDomain, remoteAsset)];
        if (assignedAssetId != bytes32(0) && assignedAssetId != assetId) {
            revert RouteAssignedToAnotherAsset(originDomain, remoteAsset, assignedAssetId);
        }
    }

    function _claimTokens(bytes32 assetId, address localToken, address wrappedToken) internal {
        if (localToken != address(0)) _assetByToken[localToken] = assetId;
        if (wrappedToken != address(0)) _assetByToken[wrappedToken] = assetId;
    }

    function _releaseTokens(bytes32 assetId, address localToken, address wrappedToken) internal {
        if (localToken != address(0) && _assetByToken[localToken] == assetId) {
            delete _assetByToken[localToken];
        }
        if (wrappedToken != address(0) && _assetByToken[wrappedToken] == assetId) {
            delete _assetByToken[wrappedToken];
        }
    }

    function _settlementToken(BridgeTypes.AssetConfig storage config)
        internal
        view
        returns (address)
    {
        return
            config.mode == BridgeTypes.AssetMode.MintBurn ? config.wrappedToken : config.localToken;
    }

    function _routeKey(bytes32 originDomain, bytes32 remoteAsset) internal pure returns (bytes32) {
        return keccak256(abi.encode(originDomain, remoteAsset));
    }

    function _configurationHash(BridgeTypes.AssetConfig memory config)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(config));
    }

    function _nextRevision(bytes32 assetId, uint64 current) internal pure returns (uint64) {
        if (current == type(uint64).max) revert RevisionOverflow(assetId);
        return current + 1;
    }
}
