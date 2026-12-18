// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {BitMath} from "v4-core/libraries/BitMath.sol";

/// @title Book
/// @notice One side of an order book: first come, first served at each price, best price first.
///
///         Every order at a level has exactly the same price, so a level is one queue of tokens. Filling moves one
///         counter, `sold`, along the queue, whether it passes one order or ten thousand. Nothing is written to the
///         orders. Each order's share is worked out later from where it stands in the queue.
///
/// @dev The idea, clearing a level without touching its orders, is from Warp (Poon and Jeffrey, SBC 2023). Positions in
///      the queue come from a Fenwick tree of order sizes, so a cancelled order leaves no gap. Filling never reads it.
library Book {
    /// @notice Prices are quote units per base unit, times this.
    uint256 internal constant PRICE_SCALE = 1e30;
    /// @notice Fee on what each side receives, in basis points, rounded up.
    uint256 internal constant FEE_BPS = 2;

    struct Level {
        uint128 total; // everything ever queued here, less what was cancelled
        uint128 sold; // the first `sold` of `total` is filled
        uint32 count;
        uint128[1 << 32] sums; // Fenwick tree over order sizes; index 0 is unused
    }

    struct Side {
        mapping(uint256 word => uint256) bitmap; // which prices have something for sale, as a 256-ary tree
        mapping(uint32 slot => Level) levels; // a lower slot is a better price
    }

    error InvalidPrice();

    // ------------------------------------------------------------------ prices

    /// @notice A price has at most 6 significant digits, like 250 or 1234.56. Slots are the prices in order.
    function toSlot(bool isBuy, uint256 price) internal pure returns (uint32) {
        uint256 digits = Math.log10(price);
        if (digits < 5 || digits > 49) revert InvalidPrice();
        uint256 unit = 10 ** (digits - 5);
        if (price % unit != 0) revert InvalidPrice();
        uint32 slot = uint32((digits - 5) * 900_000 + price / unit - 100_000);
        return isBuy ? ~slot : slot; // the best bid is the highest, the best ask the lowest
    }

    function toPrice(bool isBuy, uint32 slot) internal pure returns (uint256) {
        if (isBuy) slot = ~slot;
        return uint256(slot % 900_000 + 100_000) * 10 ** (slot / 900_000);
    }

    // ----------------------------------------------------------------- amounts

    /// @notice Base to quote, or quote to base, at `price`.
    function convert(bool fromBase, uint256 amount, uint256 price, Math.Rounding rounding)
        internal
        pure
        returns (uint256)
    {
        return fromBase
            ? Math.mulDiv(amount, price, PRICE_SCALE, rounding)
            : Math.mulDiv(amount, PRICE_SCALE, price, rounding);
    }

    /// @notice What is left of `amount` after the fee.
    function afterFee(uint256 amount) internal pure returns (uint256) {
        return amount - Math.ceilDiv(amount * FEE_BPS, 10_000);
    }

    // ------------------------------------------------------------------ queues

    /// @notice Join the back of the queue. Returns the order's place, starting at 1.
    function push(Side storage side, uint32 slot, uint128 amount) internal returns (uint32 index) {
        Level storage level = side.levels[slot];
        if (level.total == level.sold) _mark(side, slot);
        index = ++level.count;
        level.total += amount;
        // A tree node covers the `index & -index` orders that end at it.
        uint128 sum = amount;
        uint256 first = index & (uint256(index) - 1);
        for (uint256 i = uint256(index) - 1; i > first; i &= i - 1) {
            sum += level.sums[i];
        }
        level.sums[index] = sum;
    }

    /// @notice Fill up to `amount` from the front of the queue. The cost does not depend on how many orders that is.
    function take(Side storage side, uint32 slot, uint256 amount) internal returns (uint256 taken) {
        Level storage level = side.levels[slot];
        (uint128 total, uint128 sold) = (level.total, level.sold);
        taken = Math.min(amount, total - sold);
        level.sold = sold + uint128(taken);
        if (taken == total - sold) _unmark(side, slot);
    }

    /// @notice Take the unsold `amount` of order `index` out of the queue. Everyone behind it moves up.
    function remove(Side storage side, uint32 slot, uint32 index, uint128 amount) internal {
        Level storage level = side.levels[slot];
        uint256 count = level.count;
        for (uint256 i = index; i <= count; i += i & (~i + 1)) {
            level.sums[i] -= amount;
        }
        level.total -= amount;
        if (level.total == level.sold) _unmark(side, slot);
    }

    /// @notice How much of order `index`, of size `amount`, is sold.
    function soldOf(Side storage side, uint32 slot, uint32 index, uint256 amount) internal view returns (uint256) {
        Level storage level = side.levels[slot];
        uint256 ahead;
        for (uint256 i = uint256(index) - 1; i != 0; i &= i - 1) {
            ahead += level.sums[i];
        }
        uint256 sold = level.sold;
        return sold > ahead ? Math.min(sold - ahead, amount) : 0;
    }

    // -------------------------------------------------------------- best price

    function best(Side storage side) internal view returns (bool found, uint32 slot) {
        uint256 path;
        for (uint256 depth = 4; depth != 0; --depth) {
            uint256 word = side.bitmap[depth << 32 | path];
            if (word == 0) return (false, 0); // only the root can be empty
            path = path << 8 | BitMath.leastSignificantBit(word);
        }
        return (true, uint32(path));
    }

    function _mark(Side storage side, uint256 path) private {
        for (uint256 depth = 1; depth <= 4; ++depth) {
            uint256 bit = 1 << (path & 0xff);
            path >>= 8;
            uint256 word = side.bitmap[depth << 32 | path];
            side.bitmap[depth << 32 | path] = word | bit;
            if (word != 0) return;
        }
    }

    function _unmark(Side storage side, uint256 path) private {
        for (uint256 depth = 1; depth <= 4; ++depth) {
            uint256 bit = 1 << (path & 0xff);
            path >>= 8;
            uint256 word = side.bitmap[depth << 32 | path] & ~bit;
            side.bitmap[depth << 32 | path] = word;
            if (word != 0) return;
        }
    }
}
