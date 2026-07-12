// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged } from "../../src/access/ProtocolAccessManager.sol";
import { BridgeReceipt } from "../../src/core/BridgeReceipt.sol";
import { BridgeTypes } from "../../src/types/BridgeTypes.sol";
import { ERC721ReceiverMock, NonReceiver, UnitTestBase } from "./helpers/UnitTestBase.sol";

contract BridgeReceiptTest is UnitTestBase {
    bytes32 internal constant ASSET_ID = keccak256("RECEIPT_ASSET");
    bytes32 internal constant TRANSFER_ID = keccak256("TRANSFER_1");
    bytes32 internal constant REMOTE_DOMAIN = keccak256("REMOTE_DOMAIN");

    BridgeReceipt internal receipt;

    function setUp() public override {
        super.setUp();
        _grantToSelf(BRIDGE_ROLE);
        receipt = new BridgeReceipt(address(access), "Ardent Receipt", "ABR", "ipfs://receipts/");
    }

    function test_constructorAndInterfaceMetadata() public view {
        assertEq(receipt.name(), "Ardent Receipt");
        assertEq(receipt.symbol(), "ABR");
        assertEq(receipt.baseURI(), "ipfs://receipts/");
        assertEq(receipt.nextTokenId(), 1);
        assertTrue(receipt.supportsInterface(0x01ffc9a7));
        assertTrue(receipt.supportsInterface(0x80ac58cd));
        assertTrue(receipt.supportsInterface(0x5b5e139f));
        assertFalse(receipt.supportsInterface(0xffffffff));
    }

    function test_mintStoresReceiptAndIndexesTransfer() public {
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        assertEq(tokenId, 1);
        assertEq(receipt.nextTokenId(), 2);
        assertEq(receipt.ownerOf(tokenId), alice);
        assertEq(receipt.balanceOf(alice), 1);
        assertEq(receipt.tokenIdByTransferId(TRANSFER_ID), tokenId);
        assertEq(receipt.tokenURI(tokenId), "ipfs://receipts/1");

        BridgeReceipt.ReceiptRecord memory record = receipt.receiptOf(tokenId);
        assertEq(uint8(record.direction), uint8(BridgeTypes.ReceiptDirection.Inbound));
        assertEq(uint8(record.status), uint8(BridgeTypes.ReceiptStatus.Pending));
        assertEq(record.createdAt, block.timestamp);
        assertEq(record.finalizedAt, 0);
        assertEq(record.assetId, ASSET_ID);
        assertEq(record.transferId, TRANSFER_ID);
        assertEq(record.grossAmount, 1000);
        assertEq(record.netAmount, 975);
        assertEq(record.feeAmount, 25);
    }

    function test_mintSafelyCallsReceiver() public {
        ERC721ReceiverMock receiver = new ERC721ReceiverMock(true);
        uint256 tokenId = receipt.mintReceipt(address(receiver), _input(TRANSFER_ID));
        assertEq(receipt.ownerOf(tokenId), address(receiver));
        assertEq(receiver.lastOperator(), address(this));
        assertEq(receiver.lastFrom(), address(0));
        assertEq(receiver.lastTokenId(), tokenId);
    }

    function test_mintRejectsUnsafeContractReceiver() public {
        NonReceiver receiver = new NonReceiver();
        vm.expectRevert(
            abi.encodeWithSelector(BridgeReceipt.InvalidReceiver.selector, address(receiver))
        );
        receipt.mintReceipt(address(receiver), _input(TRANSFER_ID));
        assertEq(receipt.nextTokenId(), 1);
    }

    function test_mintValidatesIdentifiersRecipientAndAmounts() public {
        BridgeReceipt.ReceiptInput memory input = _input(TRANSFER_ID);
        vm.expectRevert(abi.encodeWithSelector(BridgeReceipt.InvalidReceiver.selector, address(0)));
        receipt.mintReceipt(address(0), input);

        input.assetId = bytes32(0);
        vm.expectRevert(BridgeReceipt.InvalidReceiptIdentifier.selector);
        receipt.mintReceipt(alice, input);
        input = _input(TRANSFER_ID);
        input.transferId = bytes32(0);
        vm.expectRevert(BridgeReceipt.InvalidReceiptIdentifier.selector);
        receipt.mintReceipt(alice, input);
        input = _input(TRANSFER_ID);
        input.remoteDomain = bytes32(0);
        vm.expectRevert(BridgeReceipt.InvalidReceiptIdentifier.selector);
        receipt.mintReceipt(alice, input);

        input = _input(TRANSFER_ID);
        input.netAmount = 900;
        vm.expectPartialRevert(BridgeReceipt.InvalidAmounts.selector);
        receipt.mintReceipt(alice, input);
    }

    function test_transferIdentifierCanOnlyBeMintedOnce() public {
        receipt.mintReceipt(alice, _input(TRANSFER_ID));
        vm.expectRevert(
            abi.encodeWithSelector(BridgeReceipt.DuplicateTransferId.selector, TRANSFER_ID, 1)
        );
        receipt.mintReceipt(bob, _input(TRANSFER_ID));
    }

    function test_onlyBridgeCanMintOrSetTerminalStatus() public {
        vm.startPrank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, BRIDGE_ROLE
            )
        );
        receipt.mintReceipt(alice, _input(TRANSFER_ID));
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, BRIDGE_ROLE
            )
        );
        receipt.finalizeReceipt(1);
        vm.stopPrank();
    }

    function test_finalizeAndCancelWriteTerminalStatusAndTimestamp() public {
        uint256 finalizedId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        bytes32 secondTransfer = keccak256("TRANSFER_2");
        uint256 cancelledId = receipt.mintReceipt(bob, _input(secondTransfer));
        vm.warp(block.timestamp + 100);
        receipt.finalizeReceipt(finalizedId);
        receipt.cancelReceipt(cancelledId);

        BridgeReceipt.ReceiptRecord memory finalized = receipt.receiptOf(finalizedId);
        BridgeReceipt.ReceiptRecord memory cancelled = receipt.receiptOf(cancelledId);
        assertEq(uint8(finalized.status), uint8(BridgeTypes.ReceiptStatus.Finalized));
        assertEq(uint8(cancelled.status), uint8(BridgeTypes.ReceiptStatus.Cancelled));
        assertEq(finalized.finalizedAt, block.timestamp);
        assertEq(cancelled.finalizedAt, block.timestamp);
    }

    function test_terminalStatusCannotBeChangedTwice() public {
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        receipt.finalizeReceipt(tokenId);
        vm.expectRevert(
            abi.encodeWithSelector(
                BridgeReceipt.InvalidReceiptStatus.selector,
                tokenId,
                BridgeTypes.ReceiptStatus.Finalized
            )
        );
        receipt.cancelReceipt(tokenId);
    }

    function test_ownerApprovalAllowsTransferAndIsCleared() public {
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        vm.prank(alice);
        receipt.approve(bob, tokenId);
        assertEq(receipt.getApproved(tokenId), bob);

        vm.prank(bob);
        receipt.transferFrom(alice, bob, tokenId);
        assertEq(receipt.ownerOf(tokenId), bob);
        assertEq(receipt.balanceOf(alice), 0);
        assertEq(receipt.balanceOf(bob), 1);
        assertEq(receipt.getApproved(tokenId), address(0));
    }

    function test_operatorApprovalAllowsTransfer() public {
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        vm.prank(alice);
        receipt.setApprovalForAll(bob, true);
        assertTrue(receipt.isApprovedForAll(alice, bob));

        vm.prank(bob);
        receipt.transferFrom(alice, outsider, tokenId);
        assertEq(receipt.ownerOf(tokenId), outsider);
    }

    function test_transferValidatesOwnerRecipientAndAuthorization() public {
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(BridgeReceipt.Unauthorized.selector, outsider, tokenId)
        );
        receipt.transferFrom(alice, bob, tokenId);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(BridgeReceipt.IncorrectOwner.selector, bob, alice));
        receipt.transferFrom(bob, outsider, tokenId);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(BridgeReceipt.InvalidReceiver.selector, address(0)));
        receipt.transferFrom(alice, address(0), tokenId);
    }

    function test_safeTransferAcceptsReceiverAndRejectsNonReceiver() public {
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        ERC721ReceiverMock receiver = new ERC721ReceiverMock(true);
        vm.prank(alice);
        receipt.safeTransferFrom(alice, address(receiver), tokenId, hex"cafe");
        assertEq(receipt.ownerOf(tokenId), address(receiver));
        assertEq(receiver.lastData(), hex"cafe");

        uint256 second = receipt.mintReceipt(alice, _input(keccak256("TRANSFER_2")));
        NonReceiver nonReceiver = new NonReceiver();
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(BridgeReceipt.InvalidReceiver.selector, address(nonReceiver))
        );
        receipt.safeTransferFrom(alice, address(nonReceiver), second);
        assertEq(receipt.ownerOf(second), alice);
    }

    function test_approvalValidationAndUnknownTokens() public {
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(BridgeReceipt.InvalidApprover.selector, alice));
        receipt.approve(alice, tokenId);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(BridgeReceipt.InvalidOperator.selector, alice));
        receipt.setApprovalForAll(alice, true);

        vm.expectRevert(abi.encodeWithSelector(BridgeReceipt.NonexistentToken.selector, 999));
        receipt.ownerOf(999);
        vm.expectRevert(BridgeReceipt.ZeroAddress.selector);
        receipt.balanceOf(address(0));
    }

    function test_governorCanUpdateBaseURI() public {
        receipt.setBaseURI("https://ardent.example/receipts/");
        uint256 tokenId = receipt.mintReceipt(alice, _input(TRANSFER_ID));
        assertEq(receipt.tokenURI(tokenId), "https://ardent.example/receipts/1");

        vm.expectRevert(BridgeReceipt.MetadataUnchanged.selector);
        receipt.setBaseURI("https://ardent.example/receipts/");

        vm.prank(outsider);
        vm.expectRevert(
            abi.encodeWithSelector(
                AccessManaged.AccessManagedUnauthorized.selector, outsider, GOVERNOR_ROLE
            )
        );
        receipt.setBaseURI("");
    }

    function _input(bytes32 transferId) internal pure returns (BridgeReceipt.ReceiptInput memory) {
        return BridgeReceipt.ReceiptInput({
            direction: BridgeTypes.ReceiptDirection.Inbound,
            assetId: ASSET_ID,
            transferId: transferId,
            grossAmount: 1000,
            netAmount: 975,
            feeAmount: 25,
            remoteDomain: REMOTE_DOMAIN,
            remoteRecipient: bytes32(uint256(uint160(address(0xBEEF))))
        });
    }
}
