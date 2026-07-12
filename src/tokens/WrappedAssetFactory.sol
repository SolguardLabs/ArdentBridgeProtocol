// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";
import { ArdentWrappedAsset } from "./ArdentWrappedAsset.sol";

/// @title WrappedAssetFactory
/// @notice Deterministically deploys one wrapped token per bridge asset id.
contract WrappedAssetFactory is AccessManaged {
    error WrappedAssetAlreadyExists(bytes32 assetId, address wrappedAsset);
    error WrappedAssetUnknown(address candidate);

    event WrappedAssetDeployed(
        bytes32 indexed assetId,
        address indexed wrappedAsset,
        bytes32 indexed salt,
        string name,
        string symbol,
        uint8 decimals
    );

    mapping(bytes32 assetId => address wrappedAsset) public wrappedAssetFor;
    mapping(address wrappedAsset => bytes32 assetId) public assetIdFor;

    constructor(address authority_) AccessManaged(authority_) { }

    /// @notice Deploys a wrapped asset at its deterministic CREATE2 address.
    function deployWrappedAsset(
        bytes32 assetId,
        string calldata name,
        string calldata symbol,
        uint8 decimals
    ) external onlyRole(Roles.ASSET_ADMIN) returns (address wrappedAsset) {
        return _deployWrappedAsset(assetId, name, symbol, decimals);
    }

    /// @notice Alias suited to deployment scripts that use create terminology.
    function createWrappedAsset(
        bytes32 assetId,
        string calldata name,
        string calldata symbol,
        uint8 decimals
    ) external onlyRole(Roles.ASSET_ADMIN) returns (address wrappedAsset) {
        return _deployWrappedAsset(assetId, name, symbol, decimals);
    }

    /// @notice Predicts the address for an exact asset configuration.
    function predictWrappedAssetAddress(
        bytes32 assetId,
        string calldata name,
        string calldata symbol,
        uint8 decimals
    ) external view returns (address predicted) {
        bytes32 initCodeHash = wrappedAssetInitCodeHash(assetId, name, symbol, decimals);
        bytes32 deploymentHash =
            keccak256(abi.encodePacked(bytes1(0xff), address(this), assetId, initCodeHash));
        predicted = address(uint160(uint256(deploymentHash)));
    }

    /// @notice Returns the CREATE2 initialization-code hash for a configuration.
    function wrappedAssetInitCodeHash(
        bytes32 assetId,
        string calldata name,
        string calldata symbol,
        uint8 decimals
    ) public view returns (bytes32) {
        return keccak256(
            abi.encodePacked(
                type(ArdentWrappedAsset).creationCode,
                abi.encode(address(authority), assetId, name, symbol, decimals)
            )
        );
    }

    function isWrappedAsset(address candidate) external view returns (bool) {
        return assetIdFor[candidate] != bytes32(0);
    }

    function _deployWrappedAsset(
        bytes32 assetId,
        string calldata name,
        string calldata symbol,
        uint8 decimals
    ) private returns (address wrappedAsset) {
        address existing = wrappedAssetFor[assetId];
        if (existing != address(0)) revert WrappedAssetAlreadyExists(assetId, existing);

        ArdentWrappedAsset deployed = new ArdentWrappedAsset{ salt: assetId }(
            address(authority), assetId, name, symbol, decimals
        );
        wrappedAsset = address(deployed);
        wrappedAssetFor[assetId] = wrappedAsset;
        assetIdFor[wrappedAsset] = assetId;

        emit WrappedAssetDeployed(assetId, wrappedAsset, assetId, name, symbol, decimals);
    }
}
