// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @title AmountMath
/// @notice Decimal conversion, basis-point fees and full-precision mul/div.
library AmountMath {
    enum Rounding {
        Down,
        Up
    }

    error AmountMathInvalidDecimals(uint8 fromDecimals, uint8 toDecimals);
    error AmountMathInvalidBps(uint256 bps);
    error AmountMathDivisionByZero();
    error AmountMathOverflow();
    error AmountMathUnsafeCast(uint256 value, uint8 bits);

    uint256 internal constant BPS_DENOMINATOR = 10_000;
    uint8 internal constant MAX_POWER_OF_TEN = 77;

    /// @notice Converts an amount between token decimal systems, rounding down.
    function convertDecimals(uint256 amount, uint8 fromDecimals, uint8 toDecimals)
        internal
        pure
        returns (uint256)
    {
        return convertDecimals(amount, fromDecimals, toDecimals, Rounding.Down);
    }

    /// @notice Converts an amount between decimal systems with explicit rounding.
    function convertDecimals(
        uint256 amount,
        uint8 fromDecimals,
        uint8 toDecimals,
        Rounding rounding
    ) internal pure returns (uint256 converted) {
        if (fromDecimals == toDecimals || amount == 0) return amount;

        uint8 difference =
            fromDecimals > toDecimals ? fromDecimals - toDecimals : toDecimals - fromDecimals;
        if (difference > MAX_POWER_OF_TEN) {
            revert AmountMathInvalidDecimals(fromDecimals, toDecimals);
        }
        uint256 factor = 10 ** uint256(difference);

        if (toDecimals > fromDecimals) {
            if (amount > type(uint256).max / factor) revert AmountMathOverflow();
            return amount * factor;
        }

        converted = amount / factor;
        if (rounding == Rounding.Up && amount % factor != 0) ++converted;
    }

    /// @notice Calculates a basis-point fee using full precision.
    function calculateFee(uint256 amount, uint256 feeBps, Rounding rounding)
        internal
        pure
        returns (uint256)
    {
        if (feeBps > BPS_DENOMINATOR) revert AmountMathInvalidBps(feeBps);
        return mulDiv(amount, feeBps, BPS_DENOMINATOR, rounding);
    }

    /// @notice Returns amount less its rounded-up protocol fee.
    function deductFee(uint256 amount, uint256 feeBps)
        internal
        pure
        returns (uint256 netAmount, uint256 fee)
    {
        fee = calculateFee(amount, feeBps, Rounding.Up);
        netAmount = amount - fee;
    }

    /// @notice Computes floor(x * y / denominator) without intermediate overflow.
    function mulDiv(uint256 x, uint256 y, uint256 denominator) internal pure returns (uint256) {
        return mulDiv(x, y, denominator, Rounding.Down);
    }

    /// @notice Computes x * y / denominator with a selected rounding direction.
    function mulDiv(uint256 x, uint256 y, uint256 denominator, Rounding rounding)
        internal
        pure
        returns (uint256 result)
    {
        if (denominator == 0) revert AmountMathDivisionByZero();
        bool hasRemainder = mulmod(x, y, denominator) != 0;

        uint256 productLow;
        uint256 productHigh;
        assembly ("memory-safe") {
            let mm := mulmod(x, y, not(0))
            productLow := mul(x, y)
            productHigh := sub(sub(mm, productLow), lt(mm, productLow))
        }

        if (productHigh == 0) {
            result = productLow / denominator;
        } else {
            if (denominator <= productHigh) revert AmountMathOverflow();

            uint256 remainder;
            assembly ("memory-safe") {
                remainder := mulmod(x, y, denominator)
                productHigh := sub(productHigh, gt(remainder, productLow))
                productLow := sub(productLow, remainder)
            }

            uint256 twos = denominator & (~denominator + 1);
            assembly ("memory-safe") {
                denominator := div(denominator, twos)
                productLow := div(productLow, twos)
                twos := add(div(sub(0, twos), twos), 1)
            }
            unchecked {
                productLow |= productHigh * twos;

                uint256 inverse = (3 * denominator) ^ 2;
                inverse *= 2 - denominator * inverse;
                inverse *= 2 - denominator * inverse;
                inverse *= 2 - denominator * inverse;
                inverse *= 2 - denominator * inverse;
                inverse *= 2 - denominator * inverse;
                inverse *= 2 - denominator * inverse;
                result = productLow * inverse;
            }
        }

        if (rounding == Rounding.Up && hasRemainder) {
            if (result == type(uint256).max) revert AmountMathOverflow();
            ++result;
        }
    }

    function toUint128(uint256 value) internal pure returns (uint128) {
        if (value > type(uint128).max) revert AmountMathUnsafeCast(value, 128);
        return uint128(value);
    }

    function toUint64(uint256 value) internal pure returns (uint64) {
        if (value > type(uint64).max) revert AmountMathUnsafeCast(value, 64);
        return uint64(value);
    }

    function min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

    function max(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a : b;
    }
}
