// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { AccessManaged, Roles } from "../access/ProtocolAccessManager.sol";
import { ECDSA } from "../libraries/ECDSA.sol";

/// @title ArdentWrappedAsset
/// @notice Bridge-issued ERC-20 with EIP-2612 approvals and emergency pausing.
contract ArdentWrappedAsset is AccessManaged {
    error ERC20InvalidSender(address sender);
    error ERC20InvalidReceiver(address receiver);
    error ERC20InvalidSpender(address spender);
    error ERC20InsufficientBalance(address account, uint256 balance, uint256 needed);
    error ERC20InsufficientAllowance(address spender, uint256 allowance, uint256 needed);
    error ERC20PermitExpired(uint256 deadline);
    error ERC20InvalidPermitSigner(address signer, address owner);
    error WrappedAssetInvalidAssetId();
    error WrappedAssetInvalidMetadata();
    error WrappedAssetPaused();
    error WrappedAssetNotPaused();

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event Paused(address indexed account);
    event Unpaused(address indexed account);

    bytes32 public constant PERMIT_TYPEHASH = keccak256(
        "Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"
    );
    bytes32 private constant EIP712_DOMAIN_TYPEHASH = keccak256(
        "EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"
    );

    string public name;
    string public symbol;
    uint8 public immutable decimals;
    bytes32 public immutable assetId;

    uint256 public totalSupply;
    bool public paused;

    mapping(address account => uint256 balance) public balanceOf;
    mapping(address owner => mapping(address spender => uint256 amount)) public allowance;
    mapping(address owner => uint256 nonce) public nonces;

    bytes32 private immutable _hashedName;
    bytes32 private immutable _initialDomainSeparator;
    uint256 private immutable _initialChainId;

    modifier whenNotPaused() {
        if (paused) revert WrappedAssetPaused();
        _;
    }

    constructor(
        address authority_,
        bytes32 assetId_,
        string memory name_,
        string memory symbol_,
        uint8 decimals_
    ) AccessManaged(authority_) {
        if (assetId_ == bytes32(0)) revert WrappedAssetInvalidAssetId();
        if (bytes(name_).length == 0 || bytes(symbol_).length == 0) {
            revert WrappedAssetInvalidMetadata();
        }

        assetId = assetId_;
        name = name_;
        symbol = symbol_;
        decimals = decimals_;
        _hashedName = keccak256(bytes(name_));
        _initialChainId = block.chainid;
        _initialDomainSeparator = _buildDomainSeparator();
    }

    function transfer(address recipient, uint256 amount) external whenNotPaused returns (bool) {
        _transfer(msg.sender, recipient, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        _approve(msg.sender, spender, amount);
        return true;
    }

    function transferFrom(address owner, address recipient, uint256 amount)
        external
        whenNotPaused
        returns (bool)
    {
        _spendAllowance(owner, msg.sender, amount);
        _transfer(owner, recipient, amount);
        return true;
    }

    function increaseAllowance(address spender, uint256 addedValue) external returns (bool) {
        _approve(msg.sender, spender, allowance[msg.sender][spender] + addedValue);
        return true;
    }

    function decreaseAllowance(address spender, uint256 subtractedValue) external returns (bool) {
        uint256 currentAllowance = allowance[msg.sender][spender];
        if (currentAllowance < subtractedValue) {
            revert ERC20InsufficientAllowance(spender, currentAllowance, subtractedValue);
        }
        unchecked {
            _approve(msg.sender, spender, currentAllowance - subtractedValue);
        }
        return true;
    }

    /// @notice Creates wrapped units after validated inbound settlement.
    function mint(address recipient, uint256 amount) external onlyRole(Roles.BRIDGE) whenNotPaused {
        if (recipient == address(0)) revert ERC20InvalidReceiver(recipient);
        totalSupply += amount;
        unchecked {
            balanceOf[recipient] += amount;
        }
        emit Transfer(address(0), recipient, amount);
    }

    /// @notice Destroys wrapped units as part of outbound settlement.
    function burnFromBridge(address owner, uint256 amount)
        external
        onlyRole(Roles.BRIDGE)
        whenNotPaused
    {
        if (owner == address(0)) revert ERC20InvalidSender(owner);
        uint256 balance = balanceOf[owner];
        if (balance < amount) revert ERC20InsufficientBalance(owner, balance, amount);
        unchecked {
            balanceOf[owner] = balance - amount;
            totalSupply -= amount;
        }
        emit Transfer(owner, address(0), amount);
    }

    /// @notice Sets an allowance using an EIP-2612 signature.
    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external {
        if (block.timestamp > deadline) revert ERC20PermitExpired(deadline);

        uint256 nonce = nonces[owner];
        bytes32 structHash =
            keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, nonce, deadline));
        address signer =
            ECDSA.recover(ECDSA.toTypedDataHash(DOMAIN_SEPARATOR(), structHash), v, r, s);
        if (signer != owner || owner == address(0)) revert ERC20InvalidPermitSigner(signer, owner);

        nonces[owner] = nonce + 1;
        _approve(owner, spender, value);
    }

    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return block.chainid == _initialChainId ? _initialDomainSeparator : _buildDomainSeparator();
    }

    function pause() external onlyRole(Roles.GUARDIAN) {
        if (paused) revert WrappedAssetPaused();
        paused = true;
        emit Paused(msg.sender);
    }

    function unpause() external onlyRole(Roles.GOVERNOR) {
        if (!paused) revert WrappedAssetNotPaused();
        paused = false;
        emit Unpaused(msg.sender);
    }

    function _transfer(address sender, address recipient, uint256 amount) internal {
        if (sender == address(0)) revert ERC20InvalidSender(sender);
        if (recipient == address(0)) revert ERC20InvalidReceiver(recipient);

        uint256 balance = balanceOf[sender];
        if (balance < amount) revert ERC20InsufficientBalance(sender, balance, amount);
        unchecked {
            balanceOf[sender] = balance - amount;
            balanceOf[recipient] += amount;
        }
        emit Transfer(sender, recipient, amount);
    }

    function _approve(address owner, address spender, uint256 amount) internal {
        if (owner == address(0)) revert ERC20InvalidSender(owner);
        if (spender == address(0)) revert ERC20InvalidSpender(spender);
        allowance[owner][spender] = amount;
        emit Approval(owner, spender, amount);
    }

    function _spendAllowance(address owner, address spender, uint256 amount) internal {
        uint256 currentAllowance = allowance[owner][spender];
        if (currentAllowance == type(uint256).max) return;
        if (currentAllowance < amount) {
            revert ERC20InsufficientAllowance(spender, currentAllowance, amount);
        }
        unchecked {
            allowance[owner][spender] = currentAllowance - amount;
        }
        emit Approval(owner, spender, currentAllowance - amount);
    }

    function _buildDomainSeparator() private view returns (bytes32) {
        return keccak256(
            abi.encode(
                EIP712_DOMAIN_TYPEHASH, _hashedName, keccak256("1"), block.chainid, address(this)
            )
        );
    }
}
