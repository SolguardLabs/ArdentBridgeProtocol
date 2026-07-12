// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title ECDSA
/// @notice Signature recovery with strict secp256k1 malleability checks.
library ECDSA {
    enum RecoverError {
        NoError,
        InvalidSignature,
        InvalidSignatureLength,
        InvalidSignatureS,
        InvalidSignatureV
    }

    error ECDSAInvalidSignature();
    error ECDSAInvalidSignatureLength(uint256 length);
    error ECDSAInvalidSignatureS(bytes32 s);
    error ECDSAInvalidSignatureV(uint8 v);

    // secp256k1n / 2. Signatures with a larger s value are malleable.
    uint256 private constant HALF_CURVE_ORDER =
        0x7fffffffffffffffffffffffffffffff5d576e7357a4501ddfe92f46681b20a0;

    /// @notice Recovers a signer from a standard or EIP-2098 signature.
    function recover(bytes32 digest, bytes memory signature)
        internal
        pure
        returns (address signer)
    {
        (address recovered, RecoverError err, bytes32 errorArgument) = tryRecover(digest, signature);
        _throwError(err, errorArgument);
        return recovered;
    }

    /// @notice Recovers a signer from split signature values.
    function recover(bytes32 digest, uint8 v, bytes32 r, bytes32 s)
        internal
        pure
        returns (address signer)
    {
        (address recovered, RecoverError err, bytes32 errorArgument) = tryRecover(digest, v, r, s);
        _throwError(err, errorArgument);
        return recovered;
    }

    /// @notice Attempts recovery without reverting.
    function tryRecover(bytes32 digest, bytes memory signature)
        internal
        pure
        returns (address signer, RecoverError err, bytes32 errorArgument)
    {
        if (signature.length == 65) {
            bytes32 r;
            bytes32 s;
            uint8 v;
            assembly ("memory-safe") {
                r := mload(add(signature, 0x20))
                s := mload(add(signature, 0x40))
                v := byte(0, mload(add(signature, 0x60)))
            }
            return tryRecover(digest, v, r, s);
        }

        if (signature.length == 64) {
            bytes32 r;
            bytes32 vs;
            assembly ("memory-safe") {
                r := mload(add(signature, 0x20))
                vs := mload(add(signature, 0x40))
            }
            return tryRecover(digest, r, vs);
        }

        return (address(0), RecoverError.InvalidSignatureLength, bytes32(signature.length));
    }

    /// @notice Attempts recovery from an EIP-2098 compact signature.
    function tryRecover(bytes32 digest, bytes32 r, bytes32 vs)
        internal
        pure
        returns (address signer, RecoverError err, bytes32 errorArgument)
    {
        bytes32 s =
            vs & bytes32(0x7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff);
        uint8 v = uint8((uint256(vs) >> 255) + 27);
        return tryRecover(digest, v, r, s);
    }

    /// @notice Attempts recovery from split signature values.
    function tryRecover(bytes32 digest, uint8 v, bytes32 r, bytes32 s)
        internal
        pure
        returns (address signer, RecoverError err, bytes32 errorArgument)
    {
        if (uint256(s) > HALF_CURVE_ORDER) {
            return (address(0), RecoverError.InvalidSignatureS, s);
        }

        // Some signing providers expose the recovery id as 0/1.
        if (v < 27) v += 27;
        if (v != 27 && v != 28) {
            return (address(0), RecoverError.InvalidSignatureV, bytes32(uint256(v)));
        }

        signer = ecrecover(digest, v, r, s);
        if (signer == address(0)) {
            return (address(0), RecoverError.InvalidSignature, bytes32(0));
        }
        return (signer, RecoverError.NoError, bytes32(0));
    }

    /// @notice Adds the ERC-191 personal-sign prefix for a 32-byte hash.
    function toEthSignedMessageHash(bytes32 messageHash) internal pure returns (bytes32 digest) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", messageHash));
    }

    /// @notice Builds an EIP-712 digest from a domain separator and struct hash.
    function toTypedDataHash(bytes32 domainSeparator, bytes32 structHash)
        internal
        pure
        returns (bytes32 digest)
    {
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
    }

    /// @notice Builds an ERC-191 digest bound to a validating contract.
    function toDataWithIntendedValidatorHash(address validator, bytes memory data)
        internal
        pure
        returns (bytes32 digest)
    {
        return keccak256(abi.encodePacked(hex"1900", validator, data));
    }

    function _throwError(RecoverError err, bytes32 argument) private pure {
        if (err == RecoverError.NoError) return;
        if (err == RecoverError.InvalidSignature) revert ECDSAInvalidSignature();
        if (err == RecoverError.InvalidSignatureLength) {
            revert ECDSAInvalidSignatureLength(uint256(argument));
        }
        if (err == RecoverError.InvalidSignatureS) revert ECDSAInvalidSignatureS(argument);
        if (err == RecoverError.InvalidSignatureV) {
            revert ECDSAInvalidSignatureV(uint8(uint256(argument)));
        }
        revert ECDSAInvalidSignature();
    }
}
