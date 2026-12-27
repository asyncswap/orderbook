// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {Book} from "src/Book.sol";
import {Handler} from "./AsyncSwap.t.sol";

/// @notice The same actions on the real book and on a plain one written to be obviously right, compared after each.
/// @dev The actions are the arguments of ordinary fuzz tests, so both Forge and Concolity can choose them. Concolity
///      also solves for the branches random inputs miss: `concolity explore --only Differential`.
contract BookDifferential is Test {
    using Book for Book.Side;

    uint32 constant SLOT = 7_000_123;
    Book.Side side;

    // The plain queue at one price: orders are filled one at a time.
    uint256[] size;
    uint256[] left;
    bool[] gone;

    // The plain set of prices.
    uint32[] live;

    /// @dev kind: 0 push, 1 take, 2 cancel.
    function testFuzz_queue(uint8[8] calldata kind, uint8[8] calldata which, uint96[8] calldata amount) public {
        for (uint256 i; i < 8; ++i) {
            uint256 k = kind[i] % 3;
            if (k == 0) {
                if (amount[i] == 0) continue;
                uint32 index = side.push(SLOT, amount[i]);
                size.push(amount[i]);
                left.push(amount[i]);
                gone.push(false);
                assertEq(index, size.length, "index");
            } else if (k == 1) {
                assertEq(_takeReal(amount[i]), _takePlain(amount[i]), "taken");
            } else {
                if (size.length == 0) continue;
                uint256 at = which[i] % size.length;
                if (gone[at] || left[at] == 0) continue;
                side.remove(SLOT, uint32(at + 1), uint128(left[at]));
                left[at] = 0;
                gone[at] = true;
            }
            _compareQueue();
        }
    }

    function _takeReal(uint256 amount) internal returns (uint256) {
        (bool found,) = side.best();
        return found ? side.take(SLOT, amount) : 0; // the contract only takes from a level `best` returned
    }

    function _takePlain(uint256 amount) internal returns (uint256 taken) {
        for (uint256 i; i < left.length && taken < amount; ++i) {
            uint256 x = amount - taken < left[i] ? amount - taken : left[i];
            left[i] -= x;
            taken += x;
        }
    }

    function _compareQueue() internal view {
        uint256 total;
        for (uint256 i; i < size.length; ++i) {
            total += left[i];
            if (!gone[i]) assertEq(side.soldOf(SLOT, uint32(i + 1), size[i]), size[i] - left[i], "sold");
        }
        assertEq(side.levels[SLOT].total - side.levels[SLOT].sold, total, "depth");
        (bool found, uint32 slot) = side.best();
        assertEq(found, total != 0, "found");
        if (found) assertEq(slot, SLOT, "slot");
    }

    /// @dev Prices that share none, some or all of the bitmap's words, opened and emptied in any order.
    function testFuzz_bestPrice(uint32[6] calldata slots, uint8[12] calldata order, bool[12] calldata byFill) public {
        for (uint256 i; i < 12; ++i) {
            uint32 slot = slots[order[i] % 6];
            uint256 at = _find(slot);
            if (at == live.length) {
                side.push(slot, 1);
                live.push(slot);
            } else {
                if (byFill[i]) assertEq(side.take(slot, 5), 1);
                else side.remove(slot, side.levels[slot].count, 1);
                live[at] = live[live.length - 1];
                live.pop();
            }
            uint256 lowest = type(uint256).max;
            for (uint256 j; j < live.length; ++j) {
                if (live[j] < lowest) lowest = live[j];
            }
            (bool found, uint32 best) = side.best();
            assertEq(found, live.length != 0, "found");
            if (found) assertEq(best, lowest, "best");
        }
    }

    function _find(uint32 slot) internal view returns (uint256 at) {
        while (at < live.length && live[at] != slot) ++at;
    }

    function toSlot(bool isBuy, uint256 price) external pure returns (uint32) {
        return Book.toSlot(isBuy, price);
    }

    /// @dev Which prices are allowed, and that a slot turns back into exactly its price.
    function testFuzz_price(bool isBuy, uint256 price) public view {
        _comparePrice(isBuy, price);
    }

    /// @dev Aimed at valid prices and their neighbors: random 256-bit numbers almost never have 6 digits.
    function testFuzz_priceNearValid(bool isBuy, uint24 digits, uint8 zeros, int8 off) public view {
        uint256 price = uint256(digits) * 10 ** (zeros % 60);
        if (off % 3 == 1) price += 1;
        if (off % 3 == 2 && price != 0) price -= 1;
        _comparePrice(isBuy, price);
    }

    function _comparePrice(bool isBuy, uint256 price) internal view {
        uint256 rest = price;
        uint256 zeros;
        while (rest > 999_999 && rest % 10 == 0) {
            rest /= 10;
            ++zeros;
        }
        bool valid = rest >= 100_000 && rest <= 999_999 && zeros <= 44;
        try this.toSlot(isBuy, price) returns (uint32 slot) {
            assertTrue(valid, "accepted a bad price");
            uint256 place = zeros * 900_000 + rest - 100_000;
            assertEq(slot, isBuy ? type(uint32).max - place : place, "slot");
            assertEq(Book.toPrice(isBuy, slot), price, "price");
        } catch {
            assertFalse(valid, "refused a good price");
        }
    }
}

/// @notice The whole contract, with tokens and fees, against the plain book in `Handler`.
contract AsyncSwapDifferential is Test {
    Handler h;

    function _eth() internal pure virtual returns (bool) {
        return false;
    }

    function setUp() public {
        h = new Handler(_eth());
    }

    struct Act {
        uint8 kind;
        uint8 who;
        bool isBuy;
        uint96 amount;
        uint8 price;
    }

    function testFuzz_book(Act[6] calldata acts) public {
        for (uint256 i; i < 6; ++i) {
            Act calldata a = acts[i];
            uint256 k = a.kind % 8;
            // `price` also picks the order for claims and cancels, and `who` sometimes makes the amount dust.
            if (k < 4) h.place(a.who, a.isBuy, a.amount, a.price, a.who);
            else if (k == 4) h.fill(a.who, a.isBuy, a.amount, a.price, a.who);
            else if (k == 5) h.fillAll(a.who, a.isBuy, a.amount, a.price, a.who);
            else if (k == 6) h.claim(a.price);
            else h.cancel(a.price);
            h.check();
        }
        h.exitAll();
    }
}

contract EthDifferential is AsyncSwapDifferential {
    function _eth() internal pure override returns (bool) {
        return true;
    }
}
