// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolBase} from "./Orderbook.t.sol";
import {Orderbook} from "src/Orderbook.sol";
import {CustomRevert} from "v4-core/libraries/CustomRevert.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {Currency} from "v4-core/types/Currency.sol";

/// Random actions on a book so dense that swaps keep crossing more ranges than they may clear.
/// An order the price has crossed must pay in full, whatever happens next.
contract LeftoversTest is PoolBase {
    struct Placed {
        uint256 id;
        address maker;
        int24 tick;
        bool zeroForOne;
        bool crossed;
        bool closed;
    }

    uint256 constant ACTIONS = 40;
    /// What a swap clears before it trades: it may only be refused when more than this is left.
    uint256 constant CLEARED_FIRST = 8;

    Placed[] placed;
    uint256 refused;

    function _isEth() internal pure virtual returns (bool) {
        return false;
    }

    function setUp() public {
        _deploy(_isEth());
    }

    function testFuzz_crossedOrdersPayInFull(uint256 seed) public {
        _run(seed);
    }

    /// The fuzz test proves nothing about refused swaps unless it meets some.
    function test_theRunsMeetRefusedSwaps() public {
        _run(0);
        assertGt(refused, 0, "no swap was refused");
    }

    /// External, so that a refused swap can be caught.
    function moveTo(int24 to) external {
        _moveTo(to);
    }

    function _run(uint256 seed) internal {
        for (int24 i = 1; i <= 40; ++i) {
            _add(_maker(uint24(i)), SPACING * i, true);
            _add(_maker(uint24(i)), -SPACING * i, false);
        }
        for (uint256 n; n < ACTIONS; ++n) {
            seed = uint256(keccak256(abi.encode(seed, n)));
            _act(seed % 10, seed >> 16);
        }
        _check();
        for (uint256 i; i < placed.length; ++i) {
            _close(i, i % 2 == 0);
        }
        _checkFunds(key.currency0);
        _checkFunds(key.currency1);
    }

    function _act(uint256 action, uint256 r) internal {
        (uint256 sells, uint256 buys) = _check();
        if (action < 4) _swap(int24(int256(r % 901)) - 450, sells, buys);
        else if (action < 6) _placeAway(r);
        else if (action < 8) _close(r % placed.length, (r >> 128) % 2 == 0);
        else if (action == 8) orders.clear(key, r % 4);
        else _swapAndPlace(r, sells + buys);
    }

    /// Only a swap back towards what is left may be refused, and only when it can't clear it all first.
    function _swap(int24 to, uint256 sells, uint256 buys) internal {
        bool down = _movesDown(to);
        try this.moveTo(to) {}
        catch (bytes memory why) {
            assertEq(why, _wrappedClearFirst(), "failed for another reason");
            assertGt(down ? sells : buys, CLEARED_FIRST, "refused a swap it should allow");
            ++refused;
        }
    }

    function _placeAway(uint256 r) internal {
        bool zeroForOne = r % 2 == 0;
        int24 away = int24(int256(2 + (r >> 8) % 30)) * SPACING;
        int24 base = _tick() / SPACING * SPACING;
        _add(_maker(r >> 4), zeroForOne ? base + away : base - away, zeroForOne);
    }

    function _swapAndPlace(uint256 r, uint256 left) internal {
        bool zeroForOne = r % 2 == 0;
        int24 at = (_tick() / SPACING + int24(int256((r >> 8) % 6))) * SPACING;
        address maker = _maker(r >> 4);
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? 1e19 : 0;
        vm.prank(maker);
        try orders.swapAndPlace{value: value}(key, at, zeroForOne, 1e19) returns (uint256 id, uint256, uint256) {
            if (id != 0) _track(id, maker, at, zeroForOne);
        } catch (bytes memory why) {
            assertEq(bytes4(why), Orderbook.ClearFirst.selector, "failed for another reason");
            assertGt(left, CLEARED_FIRST, "refused with few left");
        }
    }

    function _add(address maker, int24 at, bool zeroForOne) internal {
        (uint256 id,) = _place(maker, at, zeroForOne, 1e18);
        _track(id, maker, at, zeroForOne);
    }

    /// Adding to an open order keeps its id.
    function _track(uint256 id, address maker, int24 at, bool zeroForOne) internal {
        for (uint256 i; i < placed.length; ++i) {
            if (placed[i].id == id && placed[i].maker == maker && !placed[i].closed) return;
        }
        placed.push(Placed(id, maker, at, zeroForOne, false, false));
    }

    /// Notes what the price has crossed, and counts the orders on each side still to be cleared.
    function _check() internal returns (uint256 sells, uint256 buys) {
        int24 current = _tick();
        for (uint256 i; i < placed.length; ++i) {
            Placed storage order = placed[i];
            if (order.closed) continue;
            bool filled = orders.getOrderbook(order.id).filled;
            bool past = order.zeroForOne ? current >= order.tick + SPACING : current < order.tick;
            if (order.crossed) assertTrue(filled || past, "a crossed order was undone");
            if (filled || past) order.crossed = true;
            if (past && !filled) {
                if (order.zeroForOne) ++sells;
                else ++buys;
            }
        }
        assertTrue(sells == 0 || buys == 0, "both sides left over");
    }

    function _close(uint256 i, bool claim) internal {
        Placed storage order = placed[i];
        if (order.closed) return;
        (uint256 full0, uint256 full1) = _amounts(orders.liquidityOf(order.id, order.maker), order.tick);
        (uint256 got0, uint256 got1) = claim && orders.getOrderbook(order.id).filled
            ? orders.claim(order.id, order.maker)
            : _cancel(order.maker, order.id);
        if (order.crossed) {
            uint256 full = order.zeroForOne ? full1 : full0;
            // Rounding may cost a few of the token's smallest units.
            assertGe((order.zeroForOne ? got1 : got0) + 3, full - _fee(full), "a crossed order was paid short");
        }
        order.closed = true;
    }

    /// With every order closed, what is held covers the fees, and only dust more.
    function _checkFunds(Currency currency) internal view {
        uint256 held = pm.balanceOf(address(orders), currency.toId());
        uint256 fees = orders.fees(currency);
        assertGe(held, fees, "insolvent");
        assertLt(held - fees, 1e4, "stuck funds");
    }

    function _maker(uint256 i) internal view returns (address) {
        return i % 2 == 0 ? ana : ben;
    }

    /// The pool manager wraps what a hook reverts with.
    function _wrappedClearFirst() internal view returns (bytes memory) {
        return abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(orders),
            IHooks.beforeSwap.selector,
            abi.encodeWithSelector(Orderbook.ClearFirst.selector),
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
    }
}

contract LeftoversEthTest is LeftoversTest {
    function _isEth() internal pure override returns (bool) {
        return true;
    }
}
