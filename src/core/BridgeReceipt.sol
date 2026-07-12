// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";
import { BridgeTypes } from "../types/BridgeTypes.sol";

interface IERC721Receiver {
    function onERC721Received(address operator, address from, uint256 tokenId, bytes calldata data)
        external
        returns (bytes4);
}

/// @title BridgeReceipt
/// @notice ERC-721 settlement receipts carrying immutable transfer economics and terminal status.
contract BridgeReceipt is AccessManaged {
    struct ReceiptInput {
        BridgeTypes.ReceiptDirection direction;
        bytes32 assetId;
        bytes32 transferId;
        uint256 grossAmount;
        uint256 netAmount;
        uint256 feeAmount;
        bytes32 remoteDomain;
        bytes32 remoteRecipient;
    }

    struct ReceiptRecord {
        BridgeTypes.ReceiptDirection direction;
        BridgeTypes.ReceiptStatus status;
        uint48 createdAt;
        uint48 finalizedAt;
        bytes32 assetId;
        bytes32 transferId;
        uint256 grossAmount;
        uint256 netAmount;
        uint256 feeAmount;
        bytes32 remoteDomain;
        bytes32 remoteRecipient;
    }

    string public name;
    string public symbol;
    string public baseURI;
    uint256 public nextTokenId = 1;

    mapping(uint256 tokenId => address owner) private _owners;
    mapping(address owner => uint256 balance) private _balances;
    mapping(uint256 tokenId => address approved) private _tokenApprovals;
    mapping(address owner => mapping(address operator => bool approved)) private _operatorApprovals;
    mapping(uint256 tokenId => ReceiptRecord record) private _receipts;
    mapping(bytes32 transferId => uint256 tokenId) public tokenIdByTransferId;

    error ZeroAddress();
    error NonexistentToken(uint256 tokenId);
    error IncorrectOwner(address supplied, address actual);
    error Unauthorized(address caller, uint256 tokenId);
    error InvalidReceiver(address receiver);
    error InvalidApprover(address approver);
    error InvalidOperator(address operator);
    error InvalidReceiptIdentifier();
    error DuplicateTransferId(bytes32 transferId, uint256 existingTokenId);
    error InvalidAmounts(uint256 grossAmount, uint256 netAmount, uint256 feeAmount);
    error InvalidReceiptStatus(uint256 tokenId, BridgeTypes.ReceiptStatus status);
    error MetadataUnchanged();

    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);
    event ReceiptMinted(
        uint256 indexed tokenId,
        bytes32 indexed transferId,
        bytes32 indexed assetId,
        address owner,
        BridgeTypes.ReceiptDirection direction,
        uint256 grossAmount,
        uint256 netAmount,
        uint256 feeAmount
    );
    event ReceiptStatusUpdated(
        uint256 indexed tokenId,
        bytes32 indexed transferId,
        BridgeTypes.ReceiptStatus previousStatus,
        BridgeTypes.ReceiptStatus newStatus,
        uint48 timestamp
    );
    event BaseURIUpdated(string previousBaseURI, string newBaseURI);

    constructor(
        address authority_,
        string memory name_,
        string memory symbol_,
        string memory baseURI_
    ) AccessManaged(authority_) {
        name = name_;
        symbol = symbol_;
        baseURI = baseURI_;
    }

    // -------------------------------------------------------------------------
    // ERC-165 and ERC-721
    // -------------------------------------------------------------------------

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 // IERC165
            || interfaceId == 0x80ac58cd // IERC721
            || interfaceId == 0x5b5e139f; // IERC721Metadata
    }

    function balanceOf(address owner) external view returns (uint256) {
        if (owner == address(0)) revert ZeroAddress();
        return _balances[owner];
    }

    function ownerOf(uint256 tokenId) public view returns (address owner) {
        owner = _owners[tokenId];
        if (owner == address(0)) revert NonexistentToken(tokenId);
    }

    function getApproved(uint256 tokenId) external view returns (address) {
        ownerOf(tokenId);
        return _tokenApprovals[tokenId];
    }

    function isApprovedForAll(address owner, address operator) external view returns (bool) {
        return _operatorApprovals[owner][operator];
    }

    function approve(address approved, uint256 tokenId) external {
        address owner = ownerOf(tokenId);
        if (approved == owner) revert InvalidApprover(approved);
        if (msg.sender != owner && !_operatorApprovals[owner][msg.sender]) {
            revert Unauthorized(msg.sender, tokenId);
        }
        _tokenApprovals[tokenId] = approved;
        emit Approval(owner, approved, tokenId);
    }

    function setApprovalForAll(address operator, bool approved) external {
        if (operator == msg.sender) revert InvalidOperator(operator);
        _operatorApprovals[msg.sender][operator] = approved;
        emit ApprovalForAll(msg.sender, operator, approved);
    }

    function transferFrom(address from, address to, uint256 tokenId) public {
        address owner = ownerOf(tokenId);
        if (owner != from) revert IncorrectOwner(from, owner);
        if (to == address(0)) revert InvalidReceiver(to);
        if (!_isAuthorized(owner, msg.sender, tokenId)) revert Unauthorized(msg.sender, tokenId);

        delete _tokenApprovals[tokenId];
        unchecked {
            _balances[from] -= 1;
            _balances[to] += 1;
        }
        _owners[tokenId] = to;
        emit Transfer(from, to, tokenId);
    }

    function safeTransferFrom(address from, address to, uint256 tokenId) external {
        safeTransferFrom(from, to, tokenId, "");
    }

    function safeTransferFrom(address from, address to, uint256 tokenId, bytes memory data) public {
        transferFrom(from, to, tokenId);
        if (!_checkOnERC721Received(msg.sender, from, to, tokenId, data)) {
            revert InvalidReceiver(to);
        }
    }

    function tokenURI(uint256 tokenId) external view returns (string memory) {
        ownerOf(tokenId);
        string memory root = baseURI;
        if (bytes(root).length == 0) return "";
        return string.concat(root, _toString(tokenId));
    }

    // -------------------------------------------------------------------------
    // Receipt lifecycle
    // -------------------------------------------------------------------------

    function mintReceipt(address to, ReceiptInput calldata input)
        external
        onlyRole(Roles.BRIDGE)
        returns (uint256 tokenId)
    {
        tokenId = _mintReceipt(to, input, true);
    }

    function mintReceiptUnchecked(address to, ReceiptInput calldata input)
        external
        onlyRole(Roles.BRIDGE)
        returns (uint256 tokenId)
    {
        tokenId = _mintReceipt(to, input, false);
    }

    function finalizeReceipt(uint256 tokenId) external onlyRole(Roles.BRIDGE) {
        _setTerminalStatus(tokenId, BridgeTypes.ReceiptStatus.Finalized);
    }

    function cancelReceipt(uint256 tokenId) external onlyRole(Roles.BRIDGE) {
        _setTerminalStatus(tokenId, BridgeTypes.ReceiptStatus.Cancelled);
    }

    function receiptOf(uint256 tokenId) external view returns (ReceiptRecord memory) {
        ownerOf(tokenId);
        return _receipts[tokenId];
    }

    function setBaseURI(string calldata newBaseURI) external onlyRole(Roles.GOVERNOR) {
        string memory previous = baseURI;
        if (keccak256(bytes(previous)) == keccak256(bytes(newBaseURI))) revert MetadataUnchanged();
        baseURI = newBaseURI;
        emit BaseURIUpdated(previous, newBaseURI);
    }

    function _mintReceipt(address to, ReceiptInput calldata input, bool requireReceiver)
        internal
        returns (uint256 tokenId)
    {
        if (to == address(0)) revert InvalidReceiver(to);
        if (
            input.assetId == bytes32(0) || input.transferId == bytes32(0)
                || input.remoteDomain == bytes32(0)
        ) revert InvalidReceiptIdentifier();
        if (tokenIdByTransferId[input.transferId] != 0) {
            revert DuplicateTransferId(input.transferId, tokenIdByTransferId[input.transferId]);
        }
        if (input.grossAmount == 0 || input.netAmount + input.feeAmount != input.grossAmount) {
            revert InvalidAmounts(input.grossAmount, input.netAmount, input.feeAmount);
        }

        tokenId = nextTokenId++;
        uint48 timestamp = uint48(block.timestamp);
        _owners[tokenId] = to;
        _balances[to] += 1;
        tokenIdByTransferId[input.transferId] = tokenId;
        _receipts[tokenId] = ReceiptRecord({
            direction: input.direction,
            status: BridgeTypes.ReceiptStatus.Pending,
            createdAt: timestamp,
            finalizedAt: 0,
            assetId: input.assetId,
            transferId: input.transferId,
            grossAmount: input.grossAmount,
            netAmount: input.netAmount,
            feeAmount: input.feeAmount,
            remoteDomain: input.remoteDomain,
            remoteRecipient: input.remoteRecipient
        });

        emit Transfer(address(0), to, tokenId);
        emit ReceiptMinted(
            tokenId,
            input.transferId,
            input.assetId,
            to,
            input.direction,
            input.grossAmount,
            input.netAmount,
            input.feeAmount
        );

        if (requireReceiver && !_checkOnERC721Received(msg.sender, address(0), to, tokenId, "")) {
            revert InvalidReceiver(to);
        }
    }

    function _setTerminalStatus(uint256 tokenId, BridgeTypes.ReceiptStatus newStatus) internal {
        ownerOf(tokenId);
        ReceiptRecord storage record = _receipts[tokenId];
        BridgeTypes.ReceiptStatus previous = record.status;
        if (previous != BridgeTypes.ReceiptStatus.Pending) {
            revert InvalidReceiptStatus(tokenId, previous);
        }

        uint48 timestamp = uint48(block.timestamp);
        record.status = newStatus;
        record.finalizedAt = timestamp;
        emit ReceiptStatusUpdated(tokenId, record.transferId, previous, newStatus, timestamp);
    }

    function _isAuthorized(address owner, address spender, uint256 tokenId)
        internal
        view
        returns (bool)
    {
        return spender == owner || _operatorApprovals[owner][spender]
            || _tokenApprovals[tokenId] == spender;
    }

    function _checkOnERC721Received(
        address operator,
        address from,
        address to,
        uint256 tokenId,
        bytes memory data
    ) internal returns (bool) {
        if (to.code.length == 0) return true;
        try IERC721Receiver(to).onERC721Received(operator, from, tokenId, data) returns (
            bytes4 selector
        ) {
            return selector == IERC721Receiver.onERC721Received.selector;
        } catch {
            return false;
        }
    }

    function _toString(uint256 value) internal pure returns (string memory result) {
        if (value == 0) return "0";
        uint256 digits;
        uint256 copy = value;
        while (copy != 0) {
            ++digits;
            copy /= 10;
        }
        bytes memory buffer = new bytes(digits);
        while (value != 0) {
            unchecked {
                buffer[--digits] = bytes1(uint8(48 + value % 10));
                value /= 10;
            }
        }
        result = string(buffer);
    }
}
