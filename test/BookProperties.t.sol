// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Test} from "forge-std/Test.sol";
import {Book} from "src/Book.sol";

/// @notice Properties of the order book's math and queues, checked on random inputs.
contract BookProperties is Test {
    using Book for Book.Side;

    Book.Side side;

    uint256 constant S = Book.PRICE_SCALE;

    function _price(uint256 mantissa, uint256 digits) internal pure returns (uint256) {
        return bound(mantissa, 100_000, 999_999) * 10 ** bound(digits, 0, 44);
    }

    /// Every valid price has one slot and comes back unchanged, on both sides.
    function testFuzz_slotsRoundTrip(uint256 mantissa, uint256 digits, bool isBuy) public pure {
        uint256 price = _price(mantissa, digits);
        assertEq(Book.toPrice(isBuy, Book.toSlot(isBuy, price)), price);
    }

    /// A lower slot is always a better price: lower for sells, higher for buys.
    function testFuzz_slotsAreInPriceOrder(uint256 ma, uint256 da, uint256 mb, uint256 db) public pure {
        uint256 a = _price(ma, da);
        uint256 b = _price(mb, db);
        vm.assume(a < b);
        assertLt(Book.toSlot(false, a), Book.toSlot(false, b));
        assertGt(Book.toSlot(true, a), Book.toSlot(true, b));
    }

    /// The fee is never negative and never more than the amount, and a later claim never pays more than it adds.
    function testFuzz_feeIsSane(uint128 x, uint128 y) public pure {
        if (x < y) (x, y) = (y, x);
        uint256 fx = Book.afterFee(x);
        assertLe(fx, x);
        assertLe(Book.afterFee(y), fx);
        assertLe(fx - Book.afterFee(y), uint256(x) - y);
    }

    /// Paying for what a budget buys never costs more than the budget, at any price, on either side.
    function testFuzz_costFitsBudget(uint128 budget, uint256 mantissa, uint256 digits, bool isBuy) public pure {
        uint256 price = _price(mantissa, digits);
        uint256 amount = Book.convert(!isBuy, budget, price, Math.Rounding.Floor);
        assertLe(Book.convert(isBuy, amount, price, Math.Rounding.Ceil), budget);
    }

    /// Makers at a level are owed at most what was paid for it, however the fills were split.
    function testFuzz_makersNeverOwedMore(uint128 a, uint128 b, uint256 mantissa, uint256 digits, bool fromBase)
        public
        pure
    {
        uint256 price = _price(mantissa, digits);
        uint256 paid =
            Book.convert(fromBase, a, price, Math.Rounding.Ceil) + Book.convert(fromBase, b, price, Math.Rounding.Ceil);
        assertLe(Book.convert(fromBase, uint256(a) + b, price, Math.Rounding.Floor), paid);
    }

    /// Four orders, any sizes, any fill, any one cancelled: each order's share matches a queue filled one by one.
    function testFuzz_queueMatchesAPlainQueue(uint64[4] memory size, uint64 fill, uint8 cancelled) public {
        uint32 slot = 7;
        uint256 total;
        for (uint256 i; i < 4; ++i) {
            size[i] = uint64(bound(size[i], 1, type(uint64).max));
            side.push(slot, size[i]);
            total += size[i];
        }
        uint256 c = cancelled % 4;
        side.remove(slot, uint32(c + 1), size[c]); // cancelled before anything sold
        uint256 sold = side.take(slot, fill);
        uint256 ahead;
        for (uint256 i; i < 4; ++i) {
            if (i == c) continue;
            uint256 mine = sold > ahead ? Math.min(sold - ahead, size[i]) : 0;
            assertEq(side.soldOf(slot, uint32(i + 1), size[i]), mine);
            ahead += size[i];
        }
        assertEq(sold, Math.min(fill, total - size[c]));
    }

    /// The best price is the lowest marked slot, after any three marks and one emptied level.
    function testFuzz_bestIsTheLowestSlot(uint32 a, uint32 b, uint32 c, uint8 emptied) public {
        uint32[3] memory slots = [a, b, c];
        for (uint256 i; i < 3; ++i) {
            side.push(slots[i], 1);
        }
        uint32 gone = slots[emptied % 3];
        side.take(gone, type(uint128).max);
        uint256 low = type(uint256).max;
        for (uint256 i; i < 3; ++i) {
            if (slots[i] != gone && slots[i] < low) low = slots[i];
        }
        (bool found, uint32 best) = side.best();
        assertEq(found, low != type(uint256).max);
        if (found) assertEq(best, low);
    }
}
