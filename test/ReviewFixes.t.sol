// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;
import "./Orderbook.t.sol";

contract ReviewFixesTest is PoolBase {
    function setUp() public {
        _deploy(false);
    }

    /// one price step short of the end: all sold, not filled
    function test_edgePaysFee() public {
        (uint256 id,) = _place(ana, 200, true, 1e20);
        _moveToPrice(TickMath.getSqrtPriceAtTick(210) - 1);
        assertFalse(orders.getOrderbook(id).filled);
        uint256 s = vm.snapshotState();
        (uint256 a0, uint256 a1) = _cancel(ana, id);
        uint256 fee = orders.fees(key.currency1);
        emit log_named_uint("edge payout", a1);
        emit log_named_uint("edge fee", fee);
        assertEq(a0, 0);
        vm.revertToState(s);
        _moveTo(210);
        assertTrue(orders.getOrderbook(id).filled);
        (, uint256 b1) = _cancel(ana, id);
        assertApproxEqAbs(fee, orders.fees(key.currency1), 2);
        assertApproxEqRel(a1, b1, 1e8);
    }

    /// partly sold, both sides: exact fee on the sold currency only
    function test_partlySold() public {
        (uint256 s_,) = _place(ana, 100, true, 1e20);
        _moveTo(105);
        (uint256 a0, uint256 a1) = _cancel(ana, s_);
        uint256 f1 = orders.fees(key.currency1);
        assertGt(a0, 0);
        assertGt(f1, 0);
        assertEq(orders.fees(key.currency0), 0);
        assertApproxEqRel(f1, a1 * 2 / 10_000, 2e15);
        _moveTo(0);
        (uint256 b_,) = _place(ben, -110, false, 1e20);
        _moveTo(-105);
        (a0, a1) = _cancel(ben, b_);
        assertGt(a1, 0);
        assertEq(orders.fees(key.currency1), f1);
        assertApproxEqRel(orders.fees(key.currency0), a0 * 2 / 10_000, 2e15);
        _collect();
    }

    /// nothing sold, or sold and bought back: no fee
    function test_unsoldPaysNothing() public {
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e20);
        uint256 s = vm.snapshotState();
        (uint256 a0,) = _cancel(ana, id);
        assertApproxEqAbs(a0, paid, 1);
        assertEq(orders.fees(key.currency1), 0);
        vm.revertToState(s);
        _moveTo(105);
        _moveTo(50);
        (a0,) = _cancel(ana, id);
        assertGe(a0, paid);
        assertEq(orders.fees(key.currency1), 0);
        assertEq(orders.fees(key.currency0), 0);
    }

    /// crossed but left over by the limit of 8
    function test_crossedPaysFee() public {
        uint256 id;
        for (int24 i; i < 9; ++i) {
            (id,) = _place(ana, 100 + 10 * i, true, 1e21);
        }
        _moveTo(500);
        assertFalse(orders.getOrderbook(id).filled);
        uint256 s = vm.snapshotState();
        (, uint256 a1) = _cancel(ana, id);
        uint256 fee = orders.fees(key.currency1);
        assertGt(fee, 0);
        vm.revertToState(s);
        orders.clear(key, 100);
        (, uint256 b1) = _cancel(ana, id);
        assertEq(fee, orders.fees(key.currency1));
        assertApproxEqAbs(a1, b1, 1);
    }

    /// 16 old asks can't use up the limit of a new bid
    function test_oldAsksCantBlockABid() public {
        for (int24 i; i < 16; ++i) {
            _place(ben, 100 + 10 * i, true, 1e18);
        }
        _moveTo(500);
        (uint256 bid,) = _place(ana, 400, false, 1e21);
        _moveTo(300);
        assertTrue(orders.getOrderbook(bid).filled);
    }

    /// two makers whose shared proceeds rounded to nothing
    function test_sharedDustRefused() public {
        PoolKey memory k = key;
        k.fee = 3000;
        pm.initialize(k, TickMath.getSqrtPriceAtTick(299440));
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        vm.prank(ana);
        orders.place(k, 299340, false, 1.2e13);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        vm.prank(ben);
        orders.place(k, 299340, false, 1.8e13);
    }
}

contract LargeRangeTest is PoolBase {
    using StateLibrary for PoolManager;

    function _open(int24 t) internal {
        _deploy(false);
        key.fee = 10_000;
        key.tickSpacing = 200;
        pool = key.toId();
        pm.initialize(key, TickMath.getSqrtPriceAtTick(t + 201));
        deployCodeTo("Orderbook.sol:Orderbook", abi.encode(pm, key.currency1, 10e6, safe), address(orders));
        t0.mint(address(this), type(uint256).max / 4);
    }

    function trip(int24 t) public {
        swapper.swap(
            key,
            SwapParams(true, -int256(type(int128).max), TickMath.getSqrtPriceAtTick(t) + 1),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
        swapper.swap(
            key,
            SwapParams(false, -1e28, TickMath.getSqrtPriceAtTick(t + 200) - 1),
            PoolSwapTest.TestSettings(false, false),
            ""
        );
    }

    function _attack(int24 t, uint256 amount) internal returns (bool locked) {
        _open(t);
        vm.prank(ana);
        try orders.place(key, t, false, amount) returns (uint256 id, uint256) {
            uint256 n;
            for (; n < 400; ++n) {
                try this.trip(t) {}
                catch {
                    break;
                }
            }
            emit log_named_uint("round trips done", n);
            vm.prank(ana);
            try orders.cancel(id, true) {
                emit log("cancel works");
            } catch {
                locked = true;
                emit log("LOCKED");
            }
        } catch {
            emit log("order refused");
        }
    }

    function test_largeOrder() public {
        assertFalse(_attack(-554_400, 1.2e14));
    }

    function test_smallerOrder() public {
        assertFalse(_attack(-554_400, 4e13));
    }

    /// the largest order the cap accepts, found by halving, at several prices
    function test_largestAccepted() public {
        int24[5] memory at = [int24(-690_800), -554_400, -483_600, -276_400, 0];
        for (uint256 i; i < 5; ++i) {
            _open(at[i]);
            uint256 lo;
            uint256 hi = 1e29;
            for (uint256 k; k < 110; ++k) {
                uint256 mid = (lo + hi) / 2;
                uint256 s = vm.snapshotState();
                vm.prank(ana);
                try orders.place(key, at[i], false, mid) {
                    lo = mid;
                } catch {
                    hi = mid;
                }
                vm.revertToState(s);
            }
            emit log_named_int("tick", at[i]);
            emit log_named_uint("largest accepted, USDC units", lo);
            if (lo > 10e6) assertFalse(_attack(at[i], lo));
        }
    }
}
