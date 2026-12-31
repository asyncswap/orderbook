// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {ModifyLiquidityParams, SwapParams} from "v4-core/interfaces/IPoolManager.sol";
import {CustomRevert} from "v4-core/libraries/CustomRevert.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {Pool} from "v4-core/libraries/Pool.sol";
import {SafeCast} from "v4-core/libraries/SafeCast.sol";
import {SqrtPriceMath} from "v4-core/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {TransientStateLibrary} from "v4-core/libraries/TransientStateLibrary.sol";
import {LPFeeLibrary} from "v4-core/libraries/LPFeeLibrary.sol";
import {PoolDonateTest} from "v4-core/test/PoolDonateTest.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Orderbook} from "src/Orderbook.sol";
import {ClaimsMinter, Token} from "./Tokens.sol";

abstract contract PoolBase is Test {
    using StateLibrary for PoolManager;

    int24 constant SPACING = 10;
    uint24 constant FEE = 500; // 0.05%
    uint160 constant FLAGS =
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_DONATE_FLAG;
    uint256 constant MIN = 2e12; // of currency1, which stands in for USDC

    PoolManager pm;
    Orderbook orders;
    PoolSwapTest swapper;
    PoolModifyLiquidityTest lp;
    Token t0;
    Token t1;
    PoolKey key;
    PoolId pool;
    address ana = makeAddr("ana");
    address ben = makeAddr("ben");
    address safe = makeAddr("safe");

    receive() external payable {}

    /// @dev A pool at tick 0 with some liquidity everywhere.
    function _deploy(bool eth) internal {
        pm = new PoolManager(address(this));
        address at = address(uint160(uint256(0x92) << 152) | FLAGS);
        orders = Orderbook(at);
        swapper = new PoolSwapTest(pm);
        lp = new PoolModifyLiquidityTest(pm);
        (t0, t1) = (new Token(18), new Token(18));
        if (address(t0) > address(t1)) (t0, t1) = (t1, t0);
        key = PoolKey(
            Currency.wrap(eth ? address(0) : address(t0)),
            Currency.wrap(address(t1)),
            FEE,
            SPACING,
            IHooks(address(orders))
        );
        pool = key.toId();
        deployCodeTo("Orderbook.sol:Orderbook", abi.encode(pm, key.currency1, MIN, safe), at);
        pm.initialize(key, TickMath.getSqrtPriceAtTick(0));
        _fund(address(this));
        _fund(ana);
        _fund(ben);
        lp.modifyLiquidity{value: eth ? 1e24 : 0}(key, ModifyLiquidityParams(-10_000, 10_000, 1e22, 0), "");
    }

    function _fund(address who) internal {
        vm.deal(who, 1e30);
        t0.mint(who, 1e30);
        t1.mint(who, 1e30);
        address[3] memory spenders = [address(orders), address(swapper), address(lp)];
        for (uint256 i; i < 3; ++i) {
            vm.startPrank(who);
            t0.approve(spenders[i], type(uint256).max);
            t1.approve(spenders[i], type(uint256).max);
            vm.stopPrank();
        }
    }

    function _tick() internal view returns (int24 tick) {
        (, tick,,) = pm.getSlot0(pool);
    }

    /// @dev Swaps until the price is at `tick`.
    function _moveTo(int24 tick) internal {
        _moveToPrice(TickMath.getSqrtPriceAtTick(tick));
    }

    function _moveToPrice(uint160 target) internal {
        (uint160 now_,,,) = pm.getSlot0(pool);
        if (target == now_) return;
        bool zeroForOne = target < now_;
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? 1e26 : 0;
        swapper.swap{value: value}(
            key, SwapParams(zeroForOne, -1e26, target), PoolSwapTest.TestSettings(false, false), ""
        );
    }

    /// @dev The direction `_moveTo(to)` swaps in: a fall in price. It follows `_moveToPrice`, which compares sqrt prices, not
    ///      ticks: when the price sits above the tick boundary, a move to that same tick still swaps down.
    function _movesDown(int24 to) internal view returns (bool) {
        (uint160 now_,,,) = pm.getSlot0(pool);
        return TickMath.getSqrtPriceAtTick(to) < now_;
    }

    function _place(address who, int24 tick, bool zeroForOne, uint256 amount)
        internal
        returns (uint256 orderbook, uint256 paid)
    {
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? amount : 0;
        vm.prank(who);
        return orders.place{value: value}(key, tick, zeroForOne, amount);
    }

    function _swapAndPlace(address who, int24 tick, bool zeroForOne, uint256 amount)
        internal
        returns (uint256 orderbook, uint256 paid, uint256 received)
    {
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? amount : 0;
        vm.prank(who);
        return orders.swapAndPlace{value: value}(key, tick, zeroForOne, amount);
    }

    function _cancel(address who, uint256 orderbook) internal returns (uint256, uint256) {
        vm.prank(who);
        return orders.cancel(orderbook, false);
    }

    /// @dev The fee on what an order got: 0.02%, rounded up.
    function _fee(uint256 share) internal pure returns (uint256) {
        return (share * 2 + 9999) / 10_000;
    }

    /// @dev What `liquidity` in the range at `tick` has sold for at the pool's price now, rounded as the pool does.
    function _sold(uint128 liquidity, int24 tick, bool zeroForOne) internal view returns (uint256) {
        uint160 a = TickMath.getSqrtPriceAtTick(tick);
        uint160 b = TickMath.getSqrtPriceAtTick(tick + SPACING);
        (uint160 p,,,) = pm.getSlot0(pool);
        p = p < a ? a : p > b ? b : p;
        return zeroForOne
            ? SqrtPriceMath.getAmount1Delta(a, p, liquidity, false)
            : SqrtPriceMath.getAmount0Delta(p, b, liquidity, false);
    }

    /// @dev Sends all fees to the Safe. What is then left in the contract isn't a fee.
    function _collect() internal {
        for (uint256 i; i < 2; ++i) {
            Currency c = i == 0 ? key.currency0 : key.currency1;
            uint256 had = c.balanceOf(safe);
            uint256 due = orders.fees(c);
            assertEq(orders.collect(c), due);
            assertEq(c.balanceOf(safe) - had, due, "collected");
            assertEq(orders.fees(c), 0);
        }
    }

    function _held(Currency c) internal view returns (uint256) {
        return pm.balanceOf(address(orders), c.toId());
    }

    /// @dev What an order pays and gets, if it is all still to fill.
    function _amounts(uint128 liquidity, int24 tick) internal pure returns (uint256, uint256) {
        uint160 a = TickMath.getSqrtPriceAtTick(tick);
        uint160 b = TickMath.getSqrtPriceAtTick(tick + SPACING);
        return
            (SqrtPriceMath.getAmount0Delta(a, b, liquidity, true), SqrtPriceMath.getAmount1Delta(a, b, liquidity, true));
    }

    /// @dev What `amount` of currency0 is worth at the average price of the range at `tick`.
    function _worth(uint256 amount, int24 tick) internal pure returns (uint256) {
        uint256 a = TickMath.getSqrtPriceAtTick(tick);
        uint256 b = TickMath.getSqrtPriceAtTick(tick + SPACING);
        return amount * a / 2 ** 96 * b / 2 ** 96;
    }
}

contract OrderbookTest is PoolBase {
    function setUp() public virtual {
        _deploy(_eth());
    }

    function _eth() internal pure virtual returns (bool) {
        return false;
    }

    function test_sellFillsInTheSwapThatCrossesIt() public {
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e18);
        assertApproxEqAbs(paid, 1e18, 10);
        assertLe(paid, 1e18);
        _moveTo(105); // inside
        assertFalse(orders.getOrderbook(id).filled);
        _moveTo(110); // through
        Orderbook.TickOrderbook memory b = orders.getOrderbook(id);
        assertTrue(b.filled);
        assertApproxEqRel(b.proceeds, _worth(paid, 100), 1e6); // within 1e-12

        uint256 had = t1.balanceOf(ana);
        (uint256 amount0, uint256 amount1) = orders.claim(id, ana); // by anyone
        assertEq(amount0, 0);
        assertEq(t1.balanceOf(ana) - had, amount1);
        // It earned the pool's 0.05% on what it sold, and paid 0.02% of what it got.
        assertEq(orders.fees(key.currency1), _fee(b.proceeds));
        assertApproxEqRel(amount1 + _fee(b.proceeds) - b.proceeds, uint256(b.proceeds) * FEE / (1e6 - FEE), 1e12);
        vm.expectRevert(Orderbook.NoOrder.selector);
        orders.claim(id, ana);
    }

    /// @dev Only what filled pays the fee, and anyone can send it on, but only to the Safe.
    function test_theFeeGoesToTheSafe() public {
        (uint256 up,) = _place(ana, 100, true, 1e18);
        (uint256 down,) = _place(ana, -100, false, 1e18);
        (uint256 half,) = _place(ana, 200, true, 1e18);
        _moveTo(205);
        uint256 part = _sold(orders.getOrderbook(half).liquidity, 200, true);
        assertGt(part, 0);
        _cancel(ana, half); // only part of it sold, and that part pays
        assertEq(orders.fees(key.currency0), 0);
        assertEq(orders.fees(key.currency1), _fee(part));
        _collect();
        uint256 had = key.currency1.balanceOf(safe);

        uint256 sold = orders.getOrderbook(up).proceeds;
        orders.claim(up, ana);
        _moveTo(-101);
        uint256 bought = orders.getOrderbook(down).proceeds;
        vm.prank(ana);
        orders.cancel(down, true); // in claims, and it still pays
        assertEq(orders.fees(key.currency1), _fee(sold));
        assertEq(orders.fees(key.currency0), _fee(bought));

        assertEq(orders.feeRecipient(), safe);
        vm.prank(ben);
        orders.collect(key.currency1);
        assertEq(key.currency1.balanceOf(safe) - had, _fee(sold));
        assertEq(orders.fees(key.currency0), _fee(bought)); // the other is still there
        _collect();
        assertEq(orders.collect(key.currency0), 0);
        assertLe(_held(key.currency0) + _held(key.currency1), 100);
    }

    function test_needsAFeeRecipient() public {
        address at = address(uint160(uint256(0x96) << 152) | FLAGS);
        vm.expectRevert();
        this.deployTo(at, address(0));
        this.deployTo(at, safe);
        assertEq(Orderbook(at).feeRecipient(), safe);
    }

    function deployTo(address at, address recipient) external {
        deployCodeTo("Orderbook.sol:Orderbook", abi.encode(pm, key.currency1, MIN, recipient), at);
    }

    function test_buyFillsAsThePriceFalls() public {
        (uint256 id, uint256 paid) = _place(ana, -100, false, 1e18);
        _moveTo(-95);
        assertFalse(orders.getOrderbook(id).filled);
        _moveTo(-101);
        Orderbook.TickOrderbook memory b = orders.getOrderbook(id);
        assertTrue(b.filled);
        assertApproxEqRel(_worth(b.proceeds, -100), paid, 1e6);
        (uint256 amount0, uint256 amount1) = _cancel(ana, id); // cancelling a filled order pays it
        assertGt(amount0, b.proceeds);
        assertEq(amount1, 0);
    }

    /// @dev Swapping exactly to the lower end leaves the pool's tick one below it, and the order all sold.
    function test_boundaries() public {
        (uint256 up,) = _place(ana, 100, true, 1e18);
        _moveTo(109);
        assertFalse(orders.getOrderbook(up).filled);
        _moveTo(110);
        assertTrue(orders.getOrderbook(up).filled);

        (uint256 down,) = _place(ana, 50, false, 1e18);
        _moveTo(51);
        assertFalse(orders.getOrderbook(down).filled);
        _moveTo(50);
        assertEq(_tick(), 49);
        assertTrue(orders.getOrderbook(down).filled);
    }

    /// @dev The pool's tick is already the range's lower end, but some of the order is still to fill.
    function test_justInsideTheLastTickIsNotFilled() public {
        (uint256 id,) = _place(ana, -100, false, 1e18);
        _moveToPrice(TickMath.getSqrtPriceAtTick(-100) + 1e24);
        assertEq(_tick(), -100);
        assertFalse(orders.getOrderbook(id).filled);
        (uint256 amount0, uint256 amount1) = _cancel(ana, id);
        assertGt(amount0, 0.9e18);
        assertGt(amount1, 1e15);
    }

    function test_comingBackDoesNotUndoAFill() public {
        (uint256 id,) = _place(ana, 100, true, 1e18);
        _moveTo(120);
        uint256 proceeds = orders.getOrderbook(id).proceeds;
        _moveTo(0);
        _moveTo(120);
        (uint256 amount0, uint256 amount1) = orders.claim(id, ana);
        assertEq(amount0, 0);
        assertGe(amount1, proceeds);
    }

    /// @dev The risk of waiting as liquidity: a price that turns inside the range sells nothing, but still pays fees.
    function test_turningBackInsideTheRangeKeepsOnlyFees() public {
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e18);
        _moveTo(108);
        _moveTo(50);
        assertFalse(orders.getOrderbook(id).filled);
        (uint256 amount0, uint256 amount1) = _cancel(ana, id);
        assertGt(amount0, paid); // fees from the way down
        assertGt(amount1, 0); // and from the way up
        assertLt(amount1, 1e15);
    }

    function test_cancelInsideTheRangeReturnsBoth() public {
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e18);
        _moveTo(105);
        (uint256 amount0, uint256 amount1) = _cancel(ana, id);
        assertGt(amount0, paid / 3);
        assertGt(amount1, paid / 3);
        assertApproxEqRel(amount0 + amount1, paid, 0.02e18);
        _moveTo(110);
        (bool found,) = orders.nearest(pool, true, SPACING);
        assertFalse(found);
    }

    function test_cancelBeforeThePriceArrivesReturnsTheDeposit() public {
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e18);
        (uint256 amount0, uint256 amount1) = _cancel(ana, id);
        assertApproxEqAbs(amount0, paid, 2);
        assertLe(amount0, paid);
        assertEq(amount1, 0);
    }

    function test_ordersShareByAmount() public {
        (uint256 id,) = _place(ana, 100, true, 3e18);
        (uint256 same,) = _place(ben, 100, true, 1e18);
        assertEq(id, same);
        _moveTo(110);
        (, uint256 a) = _cancel(ana, id);
        (, uint256 b) = _cancel(ben, id);
        assertApproxEqRel(a, 3 * b, 1e6);
    }

    /// @dev Fees earned before someone joins stay with those who were there.
    function test_joiningLateEarnsNoEarlierFees() public {
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e18);
        _moveTo(108);
        _moveTo(50);
        _place(ben, 100, true, 1e18);
        (uint256 b0, uint256 b1) = _cancel(ben, id);
        assertLe(b0, 1e18);
        assertEq(b1, 0);
        (uint256 a0, uint256 a1) = _cancel(ana, id);
        assertGt(a0, paid);
        assertGt(a1, 0);
    }

    function test_addingToAnOrderKeepsItsFees() public {
        (uint256 id, uint256 first) = _place(ana, 100, true, 1e18);
        _moveTo(108);
        _moveTo(50);
        (, uint256 second) = _place(ana, 100, true, 5e18);
        (uint256 a0, uint256 a1) = _cancel(ana, id);
        assertGt(a0, first + second);
        assertGt(a1, 0);
    }

    function test_bothSidesCanWaitAtOneRange() public {
        (uint256 sell,) = _place(ana, 100, true, 1e18);
        _moveTo(109);
        _moveTo(100); // tick 99: the sell order is whole again
        assertEq(_tick(), 99);
        _moveTo(109);
        (uint256 buyBelow,) = _place(ben, 90, false, 1e18);
        _moveTo(110);
        assertTrue(orders.getOrderbook(sell).filled);
        (uint256 buy,) = _place(ben, 100, false, 1e18); // the range the sell order was at
        _moveTo(95);
        assertTrue(orders.getOrderbook(buy).filled);
        assertFalse(orders.getOrderbook(buyBelow).filled);
        _moveTo(90);
        assertTrue(orders.getOrderbook(buyBelow).filled);
    }

    function test_aSwapClearsAtMostMaxRangesAndAnyoneCanFinish() public {
        uint256 max = orders.MAX_RANGES();
        uint256[] memory ids = new uint256[](max + 3);
        for (uint256 i; i < ids.length; ++i) {
            (ids[i],) = _place(ana, int24(100 + 10 * int256(i)), true, 1e18);
        }
        _moveTo(500);
        for (uint256 i; i < ids.length; ++i) {
            assertEq(orders.getOrderbook(ids[i]).filled, i < max, "nearest first");
        }
        vm.prank(ben);
        assertEq(orders.clear(key, 2), 2);
        assertEq(orders.clear(key, 100), 1);
        assertEq(orders.clear(key, 100), 0);
        for (uint256 i; i < ids.length; ++i) {
            (uint256 amount0, uint256 amount1) = orders.claim(ids[i], ana);
            assertEq(amount0, 0);
            assertGt(amount1, 1e18);
        }
    }

    /// @dev A range left over by the cap is filled before the next swap trades, so that swap can't undo it.
    function test_aRangeLeftOverIsFinal() public {
        uint256 max = orders.MAX_RANGES();
        uint256 last;
        for (uint256 i; i <= max; ++i) {
            (last,) = _place(ana, int24(100 + 10 * int256(i)), true, 1e18);
        }
        _moveTo(500);
        assertFalse(orders.getOrderbook(last).filled);
        uint256 s = vm.snapshotState();
        _moveTo(0);
        assertTrue(orders.getOrderbook(last).filled);
        vm.revertToState(s);
        _swapAndPlace(ben, 0, true, 1e24); // the hook isn't called about its own swap
        assertTrue(orders.getOrderbook(last).filled);
    }

    /// @dev Past two times the cap, a swap back through what is left waits for `clear`, which anyone can call.
    function test_swapsBackWaitForClear() public {
        uint256 s = vm.snapshotState();
        _swapsBackWaitForClear(true);
        vm.revertToState(s);
        _swapsBackWaitForClear(false);
    }

    function _swapsBackWaitForClear(bool zeroForOne) internal {
        uint256 last = _cross(2 * orders.MAX_RANGES() + 1, zeroForOne);
        _refusesToSwapBack(zeroForOne);
        uint256 s = vm.snapshotState();
        vm.prank(ben);
        assertEq(orders.clear(key, 1), 1);
        _moveTo(0);
        assertEq(orders.clear(key, 100), 0);
        vm.revertToState(s);
        _cancel(ana, last); // its owner can still leave, and that clears enough
        _moveTo(0);
        assertEq(orders.clear(key, 100), 0);
    }

    /// @dev Placing, cancelling and claiming each clear a few of the ranges left over.
    function test_ordersClearWhatIsLeft() public {
        uint256 s = vm.snapshotState();
        _ordersClearWhatIsLeft(true);
        vm.revertToState(s);
        _ordersClearWhatIsLeft(false);
    }

    function _ordersClearWhatIsLeft(bool zeroForOne) internal {
        uint256 some = orders.ORDER_RANGES();
        uint256 first = orders.lastOrderbook() + 1;
        uint256 last = _cross(3 * orders.MAX_RANGES(), zeroForOne);
        uint256 left = _left();
        assertEq(left, 2 * orders.MAX_RANGES());
        (uint256 id,) = _place(ben, zeroForOne ? int24(700) : int24(-700), zeroForOne, 1e18);
        assertEq(_left(), left -= some);
        orders.claim(first, ana);
        assertEq(_left(), left -= some);
        _cancel(ana, last); // one of those left
        assertEq(_left(), left -= some + 1);
        _swapAndPlace(ben, zeroForOne ? int24(720) : int24(-720), zeroForOne, 1e18); // not reached, so it only places
        assertEq(_left(), left -= some);

        // If they can't be cleared, orders go on without it.
        vm.mockCallRevert(address(orders), abi.encodeWithSelector(Orderbook.clear.selector), "");
        _cancel(ben, id);
        orders.claim(first + 1, ana);
        _place(ben, zeroForOne ? int24(700) : int24(-700), zeroForOne, 1e18);
        vm.clearMockedCalls();
        assertEq(_left(), left);
    }

    function _left() internal returns (uint256 left) {
        uint256 s = vm.snapshotState();
        left = orders.clear(key, 100);
        vm.revertToState(s);
    }

    /// @dev A swap further away can't undo what is left, so it goes ahead, and clears more of it.
    function test_swapsAwayDontWait() public {
        uint256 s = vm.snapshotState();
        _swapsAwayDontWait(true);
        vm.revertToState(s);
        _swapsAwayDontWait(false);
    }

    function _swapsAwayDontWait(bool zeroForOne) internal {
        int24 sign = zeroForOne ? int24(1) : int24(-1);
        uint256 max = orders.MAX_RANGES();
        uint256 last = _cross(6 * max, zeroForOne); // the first swap clears `max` of them
        _moveTo(700 * sign);
        assertFalse(orders.getOrderbook(last).filled);
        _refusesToSwapBack(zeroForOne);
        (,, uint256 received) = _swapAndPlace(ben, 710 * sign, !zeroForOne, 1e18); // and the hook's own swap
        assertGt(received, 0);
        assertFalse(orders.getOrderbook(last).filled);
        assertEq(orders.clear(key, 100), max); // each of the two cleared twice `max`
        assertTrue(orders.getOrderbook(last).filled);
        _moveTo(0);
    }

    /// @dev Orders in `count` ranges on one side, all crossed by one swap. Returns the last to be cleared.
    function _cross(uint256 count, bool zeroForOne) internal returns (uint256 last) {
        int24 sign = zeroForOne ? int24(1) : int24(-1);
        for (uint256 i; i < count; ++i) {
            (uint256 id,) = _place(ana, sign * int24(100 + 10 * int256(i)), zeroForOne, 1e18);
            last = id;
        }
        _moveTo(600 * sign);
        assertFalse(orders.getOrderbook(last).filled);
    }

    function _refusesToSwapBack(bool zeroForOne) internal {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(orders),
                IHooks.beforeSwap.selector,
                abi.encodeWithSelector(Orderbook.ClearFirst.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        this.moveTo(0);
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? 1e18 : 0;
        vm.prank(ben);
        vm.expectRevert(Orderbook.ClearFirst.selector);
        orders.swapAndPlace{value: value}(key, 0, zeroForOne, 1e18);
    }

    /// @dev Whatever way the price goes, and whichever swaps are refused, an order it has crossed never goes back to unsold.
    function testFuzz_crossedOrdersStayCrossed(int256[8] memory moves) public {
        uint256[] memory ids = new uint256[](60);
        bool[] memory sold = new bool[](60);
        for (uint256 i; i < 60; ++i) {
            bool up = i < 30;
            int24 at = int24(10 * int256(i % 30 + 1));
            (ids[i],) = _place(ana, up ? at : -at, up, 1e18);
        }
        for (uint256 m; m < moves.length; ++m) {
            try this.moveTo(int24(bound(moves[m], -400, 400))) {} catch {}
            (, int24 current,,) = StateLibrary.getSlot0(pm, pool);
            for (uint256 i; i < 60; ++i) {
                Orderbook.TickOrderbook memory o = orders.getOrderbook(ids[i]);
                bool now_ = o.filled || (o.zeroForOne ? current >= o.tick + SPACING : current < o.tick);
                assertTrue(now_ || !sold[i]);
                sold[i] = now_;
            }
        }
    }

    function moveTo(int24 tick) external {
        _moveTo(tick);
    }

    function test_theNextSwapFinishesTheRest() public {
        uint256 max = orders.MAX_RANGES();
        uint256 last;
        for (uint256 i; i <= max; ++i) {
            (last,) = _place(ana, int24(100 + 10 * int256(i)), true, 1e18);
        }
        _moveTo(500);
        assertFalse(orders.getOrderbook(last).filled);
        _moveTo(499);
        assertTrue(orders.getOrderbook(last).filled);
    }

    function test_refusesWhatThePriceHasReached() public {
        _moveTo(5);
        _refuses(0, true, Orderbook.PriceAlreadyThere.selector); // inside
        _refuses(0, false, Orderbook.PriceAlreadyThere.selector);
        _refuses(-10, true, Orderbook.PriceAlreadyThere.selector); // past
        _refuses(10, false, Orderbook.PriceAlreadyThere.selector);
        _refuses(15, true, Orderbook.MisalignedTick.selector);
        _place(ana, 10, true, 1e18); // the closest on each side
        _place(ana, -10, false, 1e18);
        PoolKey memory other = key;
        other.hooks = IHooks(address(0));
        vm.expectRevert(Orderbook.WrongPool.selector);
        orders.place(other, 10, true, 1e18);
        vm.expectRevert(Orderbook.WrongPool.selector);
        orders.clear(other, 1);
    }

    function _refuses(int24 tick, bool zeroForOne, bytes4 why) internal {
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? 1e18 : 0;
        vm.prank(ana);
        vm.expectRevert(why);
        orders.place{value: value}(key, tick, zeroForOne, 1e18);
    }

    function test_minimumOnWhatIsPaidAndWhatIsAsked() public {
        _tooSmall(10, true, MIN * 99 / 100); // a seller asks for this much
        _place(ana, 10, true, MIN);
        _tooSmall(-20, false, MIN - 1); // a buyer pays it
        _place(ana, -20, false, MIN);
        _moveTo(20_010); // a price of about 7.4: less of currency0 is enough, and as much of currency1
        _place(ana, 20_020, true, MIN / 7);
        _tooSmall(19_990, false, MIN - 1);
    }

    function test_onlyUsdcPools() public {
        (Token a, Token b) = (new Token(18), new Token(18));
        if (address(a) > address(b)) (a, b) = (b, a);
        PoolKey memory other =
            PoolKey(Currency.wrap(address(a)), Currency.wrap(address(b)), FEE, SPACING, IHooks(address(orders)));
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(orders),
                IHooks.beforeInitialize.selector,
                abi.encodeWithSelector(Orderbook.NotUsdcPool.selector),
                abi.encodeWithSelector(Hooks.HookCallFailed.selector)
            )
        );
        pm.initialize(other, 2 ** 96);
        // So there is no pool to place an order in.
        vm.expectRevert(Pool.PoolNotInitialized.selector);
        orders.place(other, 10, true, 1e18);
        vm.expectRevert(Orderbook.NotPoolManager.selector);
        orders.beforeInitialize(address(this), key, 0);
        // Any other pair with it is fine.
        other = _pairWithUsdc(address(a));
        pm.initialize(other, 2 ** 96);
    }

    function _pairWithUsdc(address token) internal view returns (PoolKey memory) {
        (Currency a, Currency b) = (Currency.wrap(token), orders.usdc());
        if (!(a < b)) (a, b) = (b, a);
        return PoolKey(a, b, FEE, SPACING, IHooks(address(orders)));
    }

    function test_theWholeOrderCountsNotTheOrderbook() public {
        (uint256 id,) = _place(ana, 100, true, 1e18);
        _tooSmall(100, true, 1000); // ben's, however large the tick orderbook is
        _place(ana, 100, true, 1000); // but ana can add a little to their own
        _cancel(ana, id);
        vm.prank(ana);
        vm.expectRevert(Orderbook.OrderTooSmall.selector); // gone, so it no longer counts
        orders.place{value: _eth() ? 1000 : 0}(key, 100, true, 1000);
    }

    function _tooSmall(int24 tick, bool zeroForOne, uint256 amount) internal {
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? amount : 0;
        vm.prank(ben);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        orders.place{value: value}(key, tick, zeroForOne, amount);
    }

    function test_noMinimumStillNeedsToAskForSomething() public {
        address at = address(uint160(uint256(0x93) << 152) | FLAGS);
        deployCodeTo("Orderbook.sol:Orderbook", abi.encode(pm, key.currency1, 0, safe), at);
        key.hooks = IHooks(at);
        pm.initialize(key, TickMath.getSqrtPriceAtTick(200_000)); // one of currency1 is almost none of currency0
        vm.startPrank(ana);
        t1.approve(at, type(uint256).max);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        Orderbook(at).place(key, 199_980, false, 1e6);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        Orderbook(at).place(key, 199_980, false, 1e10); // about 20 units, and the fee would be one of them
        Orderbook(at).place(key, 199_980, false, 1e13);
        vm.stopPrank();
    }

    /// @dev One minimum covers buyers and sellers of ETH at about $3,000, with no price feed.
    function test_tenUsdcMinimum() public {
        Token usdc = new Token(6);
        Orderbook o = _tenUsdc(usdc, 0x94);
        key = PoolKey(Currency.wrap(address(0)), Currency.wrap(address(usdc)), FEE, SPACING, IHooks(address(o)));
        pm.initialize(key, TickMath.getSqrtPriceAtTick(-196_255));
        vm.startPrank(ana);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        o.place(key, -196_270, false, 9.99e6);
        o.place(key, -196_270, false, 10e6); // exactly 10 USDC is enough
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        o.place{value: 0.0033e18}(key, -196_250, true, 0.0033e18); // about $9.90 of ETH
        o.place{value: 0.0034e18}(key, -196_250, true, 0.0034e18); // about $10.20
        vm.stopPrank();
    }

    /// @dev The same with USDC as currency0, which a token's address decides.
    function test_tenUsdcMinimumAsCurrency0() public {
        (Token usdc, Token weth) = (new Token(6), new Token(18));
        while (address(weth) < address(usdc)) weth = new Token(18);
        Orderbook o = _tenUsdc(usdc, 0x95);
        key = PoolKey(Currency.wrap(address(usdc)), Currency.wrap(address(weth)), FEE, SPACING, IHooks(address(o)));
        pm.initialize(key, TickMath.getSqrtPriceAtTick(196_255));
        weth.mint(ana, 1e18);
        vm.startPrank(ana);
        weth.approve(address(o), type(uint256).max);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        o.place(key, 196_260, true, 9.99e6);
        o.place(key, 196_260, true, 10e6);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        o.place(key, 196_240, false, 0.0033e18);
        o.place(key, 196_240, false, 0.0034e18);
        vm.stopPrank();
    }

    function _tenUsdc(Token usdc, uint256 prefix) internal returns (Orderbook) {
        address at = address(uint160(prefix << 152) | FLAGS);
        deployCodeTo("Orderbook.sol:Orderbook", abi.encode(pm, usdc, 10e6, safe), at);
        usdc.mint(ana, 1e12);
        vm.prank(ana);
        usdc.approve(at, type(uint256).max);
        return Orderbook(at);
    }

    /// @dev What it costs to make a swap clear one more range, against what that costs the swap.
    function test_spamGas() public {
        uint256 value = _eth() ? MIN : 0;
        vm.startPrank(ana);
        orders.place{value: value}(key, 100, true, MIN);
        vm.cool(address(orders));
        vm.cool(address(pm));
        uint256 used = gasleft();
        orders.place{value: value}(key, 110, true, MIN);
        emit log_named_uint("placing in an empty range", used - gasleft());
        vm.stopPrank();
    }

    function test_onlyOwnersAndThePoolManager() public {
        (uint256 id,) = _place(ana, 100, true, 1e18);
        vm.prank(ben);
        vm.expectRevert(Orderbook.NoOrder.selector);
        orders.cancel(id, false);
        vm.expectRevert(Orderbook.NotFilled.selector); // so nobody can cancel for someone else
        orders.claim(id, ana);
        vm.expectRevert(Orderbook.NotPoolManager.selector);
        orders.unlockCallback("");
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        vm.prank(ana);
        orders.place(key, -100, false, 0);
    }

    /// @dev A token that won't pay the owner can't trap a filled order.
    function test_cancelAsClaims() public {
        (uint256 id,) = _place(ana, 100, true, 1e18);
        _moveTo(110);
        vm.mockCallRevert(address(t1), abi.encodeWithSelector(t1.transfer.selector, ana), "blocked");
        vm.expectRevert();
        orders.claim(id, ana);
        vm.prank(ana);
        (, uint256 amount1) = orders.cancel(id, true);
        assertEq(pm.balanceOf(ana, key.currency1.toId()), amount1);
    }

    function test_tokensThatTakeAFeeAreRefused() public {
        t1.setTransferFee(100);
        vm.prank(ana);
        vm.expectRevert(Orderbook.WrongAmountArrived.selector);
        orders.place(key, -100, false, 1e18);
    }

    function testFuzz_neverTakesMoreThanAsked(int24 at, bool zeroForOne, uint96 amount) public {
        int24 tick = int24(bound(at, 1, 80_000)) * SPACING;
        if (!zeroForOne) tick = -tick;
        amount = uint96(bound(amount, 1, 1e27));
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? amount : 0;
        uint256 had = key.currency0.balanceOf(ana) + key.currency1.balanceOf(ana);
        vm.prank(ana);
        try orders.place{value: value}(key, tick, zeroForOne, amount) returns (uint256, uint256 paid) {
            assertLe(paid, amount);
            (bool found, int24 near) = orders.nearest(pool, zeroForOne, SPACING);
            assertTrue(found);
            assertEq(near, tick);
            assertEq(had - key.currency0.balanceOf(ana) - key.currency1.balanceOf(ana), paid);
        } catch (bytes memory why) {
            // Huge amounts at extreme prices need more liquidity than fits in a tick, or in 128 bits.
            assertTrue(
                bytes4(why) == Orderbook.OrderTooSmall.selector || bytes4(why) == Pool.TickLiquidityOverflow.selector
                    || bytes4(why) == SafeCast.SafeCastOverflow.selector
                    || bytes4(why) == Orderbook.RangeTooLarge.selector
            );
            assertEq(key.currency0.balanceOf(ana) + key.currency1.balanceOf(ana), had);
        }
    }

    // ---------------------------------------------------------- swap, then rest

    /// @dev The price is inside the range. Selling pushes it out below, and the rest waits there as currency0 only.
    function test_sellSwapsToTheEdgeAndRestsTheRest() public {
        _moveTo(105);
        uint256 had0 = key.currency0.balanceOf(ana);
        uint256 had1 = key.currency1.balanceOf(ana);
        (uint256 id, uint256 paid, uint256 received) = _swapAndPlace(ana, 100, true, 100e18);
        assertEq(_tick(), 99);
        assertEq(had0 - key.currency0.balanceOf(ana), paid);
        assertEq(key.currency1.balanceOf(ana) - had1, received, "paid at once");
        assertGt(received, 1e18);
        assertApproxEqAbs(paid, 100e18, 100);
        Orderbook.TickOrderbook memory b = orders.getOrderbook(id);
        assertFalse(b.filled);
        (uint256 resting,) = _amounts(b.liquidity, 100);
        // What was swapped, at a price between the edge and where it started, and what rests are all of it.
        uint256 swapped = paid - resting;
        assertGt(swapped, 1e18);
        assertGt(received, swapped * 1.0095e18 / 1e18);

        _moveTo(110);
        assertTrue(orders.getOrderbook(id).filled);
        (uint256 amount0, uint256 amount1) = orders.claim(id, ana);
        assertEq(amount0, 0);
        assertGt(amount1, _worth(resting, 100));
    }

    function test_buySwapsToTheEdgeAndRestsTheRest() public {
        _moveTo(-95);
        uint256 had0 = key.currency0.balanceOf(ana);
        (uint256 id, uint256 paid, uint256 received) = _swapAndPlace(ana, -100, false, 100e18);
        assertEq(_tick(), -90);
        assertEq(key.currency0.balanceOf(ana) - had0, received);
        assertGt(received, 1e18);
        assertApproxEqAbs(paid, 100e18, 100);
        _moveTo(-101);
        assertTrue(orders.getOrderbook(id).filled);
        (uint256 amount0, uint256 amount1) = orders.claim(id, ana);
        assertGt(amount0, 1e18);
        assertEq(amount1, 0);
    }

    /// @dev Both ends, and one step either side of them. None may leave a remainder in a range that needs both.
    function test_swapsFromEveryEdge() public {
        for (uint256 i; i < 12; ++i) {
            uint256 snap = vm.snapshotState();
            bool sell = i % 2 == 0;
            uint160 at = TickMath.getSqrtPriceAtTick(i % 4 < 2 ? int24(100) : int24(110));
            uint256 side = i / 4;
            _moveToPrice(side == 0 ? at - 1 : side == 1 ? at : at + 1);
            (uint256 id,,) = _swapAndPlace(ana, 100, sell, 200e18);
            assertFalse(orders.getOrderbook(id).filled);
            (uint256 amount0, uint256 amount1) = _cancel(ana, id);
            assertEq(sell ? amount1 : amount0, 0, "needed both");
            vm.revertToState(snap);
        }
    }

    function test_smallOrderSwapsInFullAndRestsNothing() public {
        _moveTo(105);
        (uint256 id, uint256 paid, uint256 received) = _swapAndPlace(ana, 100, true, 1e18);
        assertEq(id, 0);
        assertEq(paid, 1e18);
        assertGt(received, 1e18); // the price is about 1.01
        assertEq(orders.lastOrderbook(), 0);
        assertGt(_tick(), 100);
    }

    /// @dev With the price not there yet, it does what `place` does.
    function test_withoutReachingItOnlyRests() public {
        uint256 snap = vm.snapshotState();
        (uint256 id, uint256 paid) = _place(ana, 100, true, 1e18);
        uint128 liquidity = orders.liquidityOf(id, ana);
        vm.revertToState(snap);
        (uint256 id2, uint256 paid2, uint256 received) = _swapAndPlace(ana, 100, true, 1e18);
        assertEq(id2, id);
        assertEq(paid2, paid);
        assertEq(received, 0);
        assertEq(orders.liquidityOf(id2, ana), liquidity);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        vm.prank(ben);
        orders.swapAndPlace(key, -100, false, 1);
    }

    /// @dev Its swap would pay one unit and buy nothing.
    function test_refusesToPayForNothing() public {
        _moveTo(105);
        vm.prank(ana);
        vm.expectRevert(Orderbook.OrderTooSmall.selector);
        orders.swapAndPlace{value: key.currency0.isAddressZero() ? 1 : 0}(key, 100, true, 1);
    }

    /// @dev What can't rest stays with its owner, unless it adds to an order that is large enough.
    function test_leavesARemainderTooSmallToRest() public {
        _moveTo(105);
        uint256 snap = vm.snapshotState();
        (uint256 id, uint256 all,) = _swapAndPlace(ana, 100, true, 100e18);
        (uint256 resting,) = _amounts(orders.getOrderbook(id).liquidity, 100);
        uint256 swapped = all - resting;
        vm.revertToState(snap);

        uint256 had = key.currency0.balanceOf(ana);
        uint256 paid;
        (id, paid,) = _swapAndPlace(ana, 100, true, swapped + MIN / 2);
        assertEq(id, 0);
        assertApproxEqAbs(paid, swapped, 10);
        assertEq(had - key.currency0.balanceOf(ana), paid);
        assertEq(address(orders).balance, 0);

        (id,) = _place(ana, 100, true, 1e18);
        _moveTo(105);
        uint128 before = orders.liquidityOf(id, ana);
        uint256 again;
        (again,,) = _swapAndPlace(ana, 100, true, 100e18);
        assertEq(again, id);
        assertGt(orders.liquidityOf(id, ana), before);
    }

    /// @dev Its own swap is one the PoolManager doesn't tell the hook about.
    function test_itsSwapFillsTheOrdersItCrosses() public {
        (uint256 near,) = _place(ben, -20, false, 1e18);
        (uint256 far,) = _place(ben, -200, false, 1e18);
        (uint256 id,, uint256 received) = _swapAndPlace(ana, -100, true, 1000e18);
        assertTrue(orders.getOrderbook(near).filled);
        assertFalse(orders.getOrderbook(far).filled);
        assertFalse(orders.getOrderbook(id).filled);
        assertGt(received, 1e18);
        (uint256 amount0,) = orders.claim(near, ben);
        assertGt(amount0, 1e18);
        _moveTo(0);
        orders.claim(id, ana);
        _cancel(ben, far);
        _collect();
        assertLe(_held(key.currency0) + _held(key.currency1), 100);
    }

    function test_swapAndPlaceRefusesWhatPlaceDoes() public {
        vm.startPrank(ana);
        vm.expectRevert(Orderbook.MisalignedTick.selector);
        orders.swapAndPlace(key, 101, true, 1e18);
        vm.expectRevert(Orderbook.WrongValue.selector);
        orders.swapAndPlace{value: 1}(key, 100, false, 1e18);
        PoolKey memory other = key;
        other.hooks = IHooks(address(0));
        vm.expectRevert(Orderbook.WrongPool.selector);
        orders.swapAndPlace(other, 100, true, 1e18);
        vm.stopPrank();
    }

    /// @dev The promise: at worst the end of the range it stops at, less the pool's fee and a unit of rounding.
    function testFuzz_swapIsNeverWorseThanTheEdge(int24 from, int24 at, bool sell, uint96 size) public {
        _moveTo(int24(bound(from, -500, 500)));
        int24 tick = int24(bound(at, -50, 50)) * SPACING;
        uint256 amount = bound(size, 1e13, 1e24);
        (uint256 id, uint256 paid, uint256 received) = _swapAndPlace(ana, tick, sell, amount);
        assertLe(paid, amount);
        uint256 resting;
        if (id != 0) {
            (uint256 a0, uint256 a1) = _amounts(orders.getOrderbook(id).liquidity, tick);
            resting = sell ? a0 : a1;
            assertApproxEqAbs(paid, amount, 1e12, "left some behind"); // rounding of one unit of liquidity
            assertTrue(sell ? _tick() < tick : _tick() >= tick + SPACING, "in range");
        }
        if (received == 0) return;
        uint256 edge = TickMath.getSqrtPriceAtTick(sell ? tick : tick + SPACING);
        uint256 worth = (paid - resting) * (1e6 - FEE) / 1e6;
        worth = sell ? worth * edge / 2 ** 96 * edge / 2 ** 96 : worth * 2 ** 96 / edge * 2 ** 96 / edge;
        assertGe(received + 10, worth, "worse than the edge");
    }

    function test_swapCostDoesNotGrowWithOrders() public {
        uint256[3] memory sizes = [uint256(1), 10, 100];
        uint256[3] memory gas;
        for (uint256 i; i < 3; ++i) {
            int24 tick = int24(100 + 100 * int256(i));
            for (uint256 j; j < sizes[i]; ++j) {
                address who = address(uint160(0xbeef00 + j));
                if (i == 2) _fund(who);
                _place(i == 2 ? who : ana, tick, true, 1e18);
            }
            _moveTo(tick - 5);
            gas[i] = _swapGas(tick + 15);
            emit log_named_uint(string.concat("swap through one range, orders = ", vm.toString(sizes[i])), gas[i]);
        }
        assertApproxEqAbs(gas[2], gas[1], 3_000);
    }

    function test_swapGas() public {
        _moveTo(5);
        emit log_named_uint("swap, no orders anywhere", _swapGas(95));
        for (uint256 n = 1; n <= 8; n *= 2) {
            int24 from = _tick();
            int24 base = (from / 10 + 1) * 10;
            for (uint256 i; i < n; ++i) {
                _place(ana, base + 10 * int24(int256(i)), true, 1e18);
            }
            emit log_named_uint(
                string.concat("swap clearing ranges = ", vm.toString(n)), _swapGas(base + 10 * int24(int256(n)) + 5)
            );
        }
    }

    function _swapGas(int24 to) internal returns (uint256 used) {
        vm.cool(address(orders));
        vm.cool(address(pm));
        used = gasleft();
        _moveTo(to);
        used -= gasleft();
    }
}

contract OrderbookEthTest is OrderbookTest {
    function _eth() internal pure override returns (bool) {
        return true;
    }

    function test_ethIsRefunded() public {
        uint256 had = ana.balance;
        (, uint256 paid) = _place(ana, 100, true, 1e18 + 7);
        assertEq(had - ana.balance, paid);
        assertEq(address(orders).balance, 0);
        vm.prank(ana);
        vm.expectRevert(Orderbook.WrongValue.selector);
        orders.place{value: 1}(key, 100, true, 2);
        vm.prank(ana);
        vm.expectRevert(Orderbook.WrongValue.selector);
        orders.place{value: 1}(key, -100, false, 1);
    }
}

/// @notice Random orders, cancels, claims and swaps.
contract PoolHandler is PoolBase {
    address[3] who;
    uint256 public fills;
    uint256 public cancels;
    uint256 public partly;
    uint256 public capped;
    uint256 public refused;
    uint256 public swapped;
    uint256 public both;

    constructor(bool eth) {
        _deploy(eth);
        who = [ana, ben, makeAddr("third")];
        _fund(who[2]);
    }

    function place(uint256 w, int256 at, bool zeroForOne, uint256 amount) external {
        int24 base = (_tick() / SPACING) * SPACING;
        int24 off = int24(bound(at, 2, 20)) * SPACING;
        // Of every size, and often close to the minimum.
        amount = bound(amount >> 8, 1, 9.99e12) * 10 ** (amount % 9);
        address by = who[w % 3];
        int24 tick = zeroForOne ? base + off : base - off;
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? amount : 0;
        vm.prank(by);
        try orders.place{value: value}(key, tick, zeroForOne, amount) {}
        catch (bytes memory why) {
            assertEq(bytes4(why), Orderbook.OrderTooSmall.selector);
            assertLt(amount, 2.2e12, "refused a large enough order"); // prices here are within 6% of 1
            ++refused;
        }
        check();
    }

    /// @dev Anywhere near the price: short of it, inside or past it.
    function swapAndPlace(uint256 w, int256 at, bool zeroForOne, uint256 amount) external {
        int24 tick = (_tick() / SPACING + int24(bound(at, -12, 12))) * SPACING;
        if (tick > 300 || tick < -300) return;
        amount = bound(amount >> 8, 1, 9.99e12) * 10 ** (amount % 11);
        address by = who[w % 3];
        uint256 had0 = key.currency0.balanceOf(by);
        uint256 had1 = key.currency1.balanceOf(by);
        uint256 before = _filled();
        uint256 crossed = check();
        bool traded;
        uint256 value = zeroForOne && key.currency0.isAddressZero() ? amount : 0;
        vm.prank(by);
        try orders.swapAndPlace{value: value}(key, tick, zeroForOne, amount) returns (
            uint256 id, uint256 paid, uint256 received
        ) {
            assertLe(paid, amount, "took too much");
            assertEq(key.currency0.balanceOf(by) + (zeroForOne ? paid : 0), had0 + (zeroForOne ? 0 : received));
            assertEq(key.currency1.balanceOf(by) + (zeroForOne ? 0 : paid), had1 + (zeroForOne ? received : 0));
            traded = received != 0;
            if (traded) ++swapped;
            if (received != 0 && id != 0) ++both;
        } catch (bytes memory why) {
            assertEq(bytes4(why), Orderbook.OrderTooSmall.selector);
            assertLt(amount, 2.2e12, "refused a large enough order");
        }
        uint256 now_ = _filled() - before;
        if (!traded) assertLe(check(), crossed, "crossed without a swap"); // some can be left from a capped one
        else if (now_ != orders.MAX_RANGES()) assertEq(check(), 0, "its swap left a crossed order");
        else check();
    }

    function move(int256 to, uint256 past) external {
        uint256 before = _filled();
        int24 tick = int24(bound(to, -300, 300));
        if (past % 2 == 0) tick = tick / SPACING * SPACING; // the ends of ranges, half the time
        uint160 at = TickMath.getSqrtPriceAtTick(tick);
        // On the tick, or anywhere up to the next one.
        if (past % 3 != 0) at += uint160(past % (TickMath.getSqrtPriceAtTick(tick + 1) - at));
        (uint160 was,,,) = StateLibrary.getSlot0(pm, pool);
        uint256 crossed = check();
        _moveToPrice(at);
        uint256 now_ = _filled() - before;
        fills += now_;
        // Already there, so there was no swap to clear what a capped one left.
        if (at == was) assertEq(check(), crossed, "nothing moved");
        else if (now_ == orders.MAX_RANGES()) ++capped;
        else assertEq(check(), 0, "a swap left a crossed order");
    }

    function _filled() internal view returns (uint256 n) {
        for (uint256 id = 1; id <= orders.lastOrderbook(); ++id) {
            if (orders.getOrderbook(id).filled) ++n;
        }
    }

    function clear(uint256 max) external {
        uint256 crossed = check();
        uint256 cleared = orders.clear(key, max % 5);
        assertEq(cleared, crossed < max % 5 ? crossed : max % 5, "cleared");
        assertEq(check(), crossed - cleared, "left to clear");
    }

    function close(uint256 w, uint256 i, bool byClaim) external {
        if (orders.lastOrderbook() == 0) return;
        _closeOne(1 + i % orders.lastOrderbook(), who[w % 3], byClaim);
        check();
    }

    function _closeOne(uint256 id, address by, bool byClaim) internal {
        uint128 mine = orders.liquidityOf(id, by);
        if (mine == 0) return;
        Orderbook.TickOrderbook memory b = orders.getOrderbook(id);
        uint256 had0 = key.currency0.balanceOf(by);
        uint256 had1 = key.currency1.balanceOf(by);
        uint256 fees0 = orders.fees(key.currency0);
        uint256 fees1 = orders.fees(key.currency1);
        uint256 sold = b.filled ? uint256(b.proceeds) * mine / b.liquidity : _sold(mine, b.tick, b.zeroForOne);
        uint256 a0;
        uint256 a1;
        if (b.filled && byClaim) (a0, a1) = orders.claim(id, by);
        else (a0, a1) = _cancel(by, id);
        assertEq(key.currency0.balanceOf(by) - had0, a0, "paid 0");
        assertEq(key.currency1.balanceOf(by) - had1, a1, "paid 1");
        if (!b.filled) {
            ++cancels;
            if (sold != 0) ++partly;
        }
        assertGe(b.zeroForOne ? a1 : a0, sold - _fee(sold), "what it sold for");
        (fees0, fees1) = b.zeroForOne ? (fees0, fees1 + _fee(sold)) : (fees0 + _fee(sold), fees1);
        assertEq(orders.fees(key.currency0), fees0, "fee 0");
        assertEq(orders.fees(key.currency1), fees1, "fee 1");
        assertEq(orders.liquidityOf(id, by), 0);
    }

    /// @dev Compared with every tick orderbook ever made: shares add up, open ones are findable, nothing crossed is forgotten.
    /// @return crossed Open tick orderbooks the price is past. Only a swap past `MAX_RANGES` may leave any.
    function check() public view returns (uint256 crossed) {
        int24 tick = _tick();
        (bool foundUp, int24 up) = orders.nearest(pool, true, SPACING);
        (bool foundDown, int24 down) = orders.nearest(pool, false, SPACING);
        bool anyUp;
        bool anyDown;
        for (uint256 id = 1; id <= orders.lastOrderbook(); ++id) {
            Orderbook.TickOrderbook memory b = orders.getOrderbook(id);
            uint256 sum;
            for (uint256 i; i < 3; ++i) {
                uint128 one = orders.liquidityOf(id, who[i]);
                sum += one;
                if (one == 0) continue;
                (, uint256 amount1) = _amounts(one, b.tick);
                assertGe(amount1, MIN, "under the minimum");
            }
            if (b.filled) {
                assertLe(sum, b.liquidity, "filled shares");
                continue;
            }
            assertEq(sum, b.liquidity, "open shares");
            if (b.liquidity == 0) continue;
            assertEq(orders.openOrderbook(pool, b.zeroForOne, b.tick), id, "findable");
            bytes32 position = keccak256(
                abi.encodePacked(address(orders), b.tick, b.tick + SPACING, bytes32(uint256(b.zeroForOne ? 1 : 0)))
            );
            assertEq(StateLibrary.getPositionLiquidity(pm, pool, position), b.liquidity, "in the pool");
            if (b.zeroForOne) {
                anyUp = true;
                assertTrue(foundUp && up <= b.tick, "nearest above");
                if (tick >= b.tick + SPACING) ++crossed;
            } else {
                anyDown = true;
                assertTrue(foundDown && down >= b.tick, "nearest below");
                if (tick < b.tick) ++crossed;
            }
        }
        assertEq(foundUp, anyUp, "none above");
        assertEq(foundDown, anyDown, "none below");
        assertEq(address(orders).balance, 0);
        assertEq(t0.balanceOf(address(orders)) + t1.balanceOf(address(orders)), 0);
    }

    /// @dev Everyone can always leave, in any order, and only rounding dust is left behind.
    function exitAll() external {
        uint256 n = orders.lastOrderbook();
        for (uint256 id = n; id != 0; --id) {
            for (uint256 i; i < 3; ++i) {
                _closeOne(id, who[(i + id) % 3], i == 1);
            }
        }
        check();
        _collect();
        assertLe(_held(key.currency0), 10 * n + 100, "dust 0");
        assertLe(_held(key.currency1), 10 * n + 100, "dust 1");
    }
}

/// @dev Its tokens call it as they move, and it then swaps through its own order, paying in claims.
contract SwappingOwner {
    PoolManager immutable PM;
    Orderbook immutable ORDERS;
    PoolKey key;
    uint160 public target;
    uint256 public swaps;

    constructor(PoolManager pm, Orderbook orders, PoolKey memory k) {
        (PM, ORDERS, key) = (pm, orders, k);
        Token(Currency.unwrap(k.currency0)).approve(address(orders), type(uint256).max);
    }

    function place(int24 tick, uint256 amount) external returns (uint256 id) {
        (id,) = ORDERS.place(key, tick, true, amount);
    }

    function arm(uint160 to) external {
        target = to;
    }

    function cancel(uint256 id) external returns (uint256, uint256) {
        return ORDERS.cancel(id, false);
    }

    function onTokenMove() external {
        if (target == 0 || !StateHelper.unlocked(PM)) return;
        uint160 to = target;
        target = 0;
        ++swaps;
        BalanceDelta d = PM.swap(key, SwapParams(false, -1e24, to), "");
        PM.burn(address(this), key.currency1.toId(), uint128(-d.amount1()));
        PM.mint(address(this), key.currency0.toId(), uint128(d.amount0()));
        // Another action can't start inside this one.
        try ORDERS.place(key, 1000, true, 1) {
            revert("nested");
        } catch {}
        try ORDERS.clear(key, 8) {
            revert("nested");
        } catch {}
    }
}

library StateHelper {
    using TransientStateLibrary for PoolManager;

    function unlocked(PoolManager pm) internal view returns (bool) {
        return pm.isUnlocked();
    }
}

contract OrderbookReentrancyTest is PoolBase {
    function setUp() public {
        _deploy(false);
    }

    function test_swappingThroughAnOrderWhileItIsPaidFor() public {
        _swapDuring(true);
    }

    function test_swappingThroughAnOrderWhileAnotherIsPaidOut() public {
        _swapDuring(false);
    }

    function _swapDuring(bool placing) internal {
        SwappingOwner owner = new SwappingOwner(pm, orders, key);
        t0.mint(address(owner), 1e24);
        ClaimsMinter minter = new ClaimsMinter(pm);
        minter.mint(address(owner), key.currency1, 1e24);
        (uint256 id,) = _place(ana, 100, true, 1e18);
        uint256 far = owner.place(200, 1e18);
        t0.setHook(address(owner));
        owner.arm(TickMath.getSqrtPriceAtTick(150));
        if (placing) assertEq(owner.place(100, 1e18), id);
        else owner.cancel(far);
        assertEq(owner.swaps(), 1);
        t0.setHook(address(0));

        assertTrue(orders.getOrderbook(id).filled);
        (, uint256 a) = orders.claim(id, ana);
        assertGt(a, 1e18);
        if (placing) {
            (, uint256 b) = owner.cancel(id);
            assertApproxEqAbs(a, b, 2);
            owner.cancel(far);
        }
        _collect();
        assertLe(_held(key.currency0) + _held(key.currency1), 100);
    }
}

/// @dev The handler itself: a swap past 11 ranges leaves 3, and moving to the price it is already at clears none of them.
contract PoolHandlerTest is Test {
    function test_movingNowhereClearsNothing() public {
        PoolHandler h = new PoolHandler(true);
        for (int256 i = 2; i < 13; ++i) {
            h.place(0, i, true, 9e12 << 8);
        }
        h.move(300, 0);
        assertEq(h.check(), 3);
        h.move(300, 0);
        assertEq(h.check(), 3);
    }
}

contract OrderbookInvariants is Test {
    PoolHandler h;

    function _eth() internal pure virtual returns (bool) {
        return false;
    }

    function setUp() public {
        h = new PoolHandler(_eth());
        targetContract(address(h));
        bytes4[] memory f = new bytes4[](8);
        (f[0], f[1], f[2]) = (h.place.selector, h.place.selector, h.move.selector);
        (f[3], f[4], f[5]) = (h.move.selector, h.close.selector, h.clear.selector);
        (f[6], f[7]) = (h.swapAndPlace.selector, h.swapAndPlace.selector);
        targetSelector(FuzzSelector(address(h), f));
    }

    function invariant_everyoneCanLeave() public view {
        h.check();
    }

    function afterInvariant() public {
        h.exitAll();
        emit log_named_uint("partly sold cancels", h.partly());
    }
}

contract OrderbookEthInvariants is OrderbookInvariants {
    function _eth() internal pure override returns (bool) {
        return true;
    }
}

/// @dev Someone who can mint currency0 without limit tries to make the fees of an order too large for Uniswap to pay out, which
///      would freeze it.
contract HostileTokenTest is PoolBase {
    using StateLibrary for PoolManager;

    uint24 constant HIGHEST_FEE = 10_000;
    int24 constant AT = -483_600; // $0.000000001 for a token with 18 decimals, if the dollar has 6

    /// @dev Ana waits to buy the cheap token with $1,000, in a pool with nothing else.
    function _cheapToken(uint24 fee) internal returns (uint256 id) {
        _deploy(false);
        key.fee = fee;
        pool = key.toId();
        pm.initialize(key, TickMath.getSqrtPriceAtTick(AT + 25));
        address at = address(orders);
        deployCodeTo("Orderbook.sol:Orderbook", abi.encode(pm, key.currency1, 10e6, safe), at);
        (id,) = _place(ana, AT, false, 1000e6);
        t0.mint(address(this), type(uint256).max / 4);
    }

    function _hugeSwap(int24 to) internal {
        (uint160 now_,,,) = pm.getSlot0(pool);
        uint160 target = TickMath.getSqrtPriceAtTick(to);
        int256 amount = target < now_ ? -int256(type(int128).max) : -1e26;
        swapper.swap(key, SwapParams(target < now_, amount, target), PoolSwapTest.TestSettings(false, false), "");
    }

    function test_donationsAreRefused() public {
        uint256 id = _cheapToken(3000);
        _hugeSwap(AT + 5);
        PoolDonateTest donor = new PoolDonateTest(pm);
        t0.approve(address(donor), type(uint256).max);
        bytes memory refused = abi.encodeWithSelector(
            CustomRevert.WrappedError.selector,
            address(orders),
            IHooks.beforeDonate.selector,
            abi.encodeWithSelector(Orderbook.DonationsRefused.selector),
            abi.encodeWithSelector(Hooks.HookCallFailed.selector)
        );
        vm.expectRevert(refused);
        donor.donate(key, uint128(type(int128).max), 0, "");
        vm.expectRevert(refused);
        donor.donate(key, 1, 0, "");
        _cancel(ana, id);
    }

    /// @dev At the highest fee, all the swapping one block could hold leaves the fees far below the limit.
    function test_swapsCantFreezeAnOrder() public {
        uint256 id = _cheapToken(HIGHEST_FEE);
        for (uint256 i; i < 300; ++i) {
            _hugeSwap(AT + 1);
            _hugeSwap(AT + 9);
        }
        vm.prank(ana);
        (uint256 amount0,) = orders.cancel(id, true);
        assertGt(amount0, 0);
        assertLt(amount0, uint256(uint128(type(int128).max)) / 1e6);
    }

    /// @dev And the price can still go through, which fills the order.
    function test_hugeSwapThroughFills() public {
        uint256 id = _cheapToken(HIGHEST_FEE);
        _hugeSwap(AT - 10);
        assertTrue(orders.getOrderbook(id).filled);
        orders.claim(id, ana);
    }

    function test_onlyThreeFeeTiers() public {
        _deploy(false); // the pool it makes is the 0.05% one
        uint24[8] memory wrong = [0, 100, 501, 2999, 10_001, 999_999, 1_000_000, LPFeeLibrary.DYNAMIC_FEE_FLAG];
        for (uint256 i; i < 8; ++i) {
            key.fee = wrong[i];
            vm.expectRevert(
                abi.encodeWithSelector(
                    CustomRevert.WrappedError.selector,
                    address(orders),
                    IHooks.beforeInitialize.selector,
                    abi.encodeWithSelector(Orderbook.WrongFeeTier.selector),
                    abi.encodeWithSelector(Hooks.HookCallFailed.selector)
                )
            );
            pm.initialize(key, 2 ** 96);
        }
        key.fee = 3000;
        pm.initialize(key, 2 ** 96);
        key.fee = 10_000;
        pm.initialize(key, 2 ** 96);
    }
}
