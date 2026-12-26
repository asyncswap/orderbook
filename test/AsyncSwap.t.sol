// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Test, stdError} from "forge-std/Test.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager, ModifyLiquidityParams, SwapParams} from "v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {PoolModifyLiquidityTest} from "v4-core/test/PoolModifyLiquidityTest.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {AsyncSwap, Claims, Minimum, Order} from "src/AsyncSwap.sol";
import {Book} from "src/Book.sol";
import {IFiller} from "src/IFiller.sol";

interface ITokenHook {
    function onTokenMove() external;
}

contract Token is ERC20 {
    uint8 immutable DECIMALS;
    uint256 public burnBps;
    address hook;

    constructor(uint8 d) ERC20("T", "T") {
        DECIMALS = d;
    }

    function decimals() public view override returns (uint8) {
        return DECIMALS;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setTransferFee(uint256 bps) external {
        burnBps = bps;
    }

    /// @dev Like ERC-777: `who` is called before and after its tokens move, in or out.
    function setHook(address who) external {
        hook = who;
    }

    function _update(address from, address to, uint256 value) internal override {
        bool hooked = hook != address(0) && (from == hook || to == hook);
        if (hooked) ITokenHook(hook).onTokenMove();
        super._update(from, to, value);
        if (hooked) ITokenHook(hook).onTokenMove();
        if (burnBps != 0 && from != address(0) && to != address(0)) {
            super._update(to, address(0), value * burnBps / 1e4);
        }
    }
}

/// @dev Pays for a fill with a swap in the pool: the pool's liquidity is just another buyer.
contract PoolFiller is IFiller {
    AsyncSwap immutable SWAP;
    IPoolManager immutable PM;

    constructor(AsyncSwap s) {
        (SWAP, PM) = (s, s.poolManager());
    }

    receive() external payable {}

    function run(Currency base, Currency quote, bool isBuy, uint256 amountIn, uint256 limit, PoolKey calldata key)
        external
    {
        ERC20(Currency.unwrap(isBuy ? quote : base)).approve(address(SWAP), type(uint256).max);
        SWAP.fill(base, quote, isBuy, amountIn, limit, Claims.None, abi.encode(key));
    }

    function onFill(Currency input, Currency output, uint256, uint256 received, bytes calldata data) external {
        require(msg.sender == address(SWAP));
        PoolKey memory key = abi.decode(data, (PoolKey));
        bool zeroForOne = output == key.currency0;
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        BalanceDelta d = PM.swap(key, SwapParams(zeroForOne, -int256(received), limit), "");
        PM.sync(output);
        if (output.isAddressZero()) {
            PM.settle{value: received}();
        } else {
            ERC20(Currency.unwrap(output)).transfer(address(PM), received);
            PM.settle();
        }
        PM.take(input, address(this), uint128(zeroForOne ? d.amount1() : d.amount0()));
    }
}

/// @dev Cancels its own order, and claims and cancels it again, while filling it.
contract Reenterer is IFiller {
    AsyncSwap immutable SWAP;
    Order order;

    constructor(AsyncSwap s) {
        SWAP = s;
    }

    function attack(Currency base, Currency quote, uint256 price) external {
        ERC20(Currency.unwrap(base)).approve(address(SWAP), type(uint256).max);
        ERC20(Currency.unwrap(quote)).approve(address(SWAP), type(uint256).max);
        (order,,) = SWAP.place(base, quote, false, 100e18, price, Claims.None);
        SWAP.fill(base, quote, true, 10_000e6, price, Claims.None, "x");
    }

    function onFill(Currency, Currency, uint256, uint256, bytes calldata) external {
        SWAP.cancel(order, false);
        try SWAP.cancel(order, false) {
            revert("cancelled twice");
        } catch {}
        try SWAP.claim(order) {
            revert("claimed after cancel");
        } catch {}
    }
}

/// @dev Flash fills all or nothing, and pays from its own balance.
contract AllFiller is IFiller {
    AsyncSwap immutable SWAP;
    uint256 public calls;

    constructor(AsyncSwap s) {
        SWAP = s;
    }

    function run(Currency base, Currency quote, uint256 amountIn, uint256 limit) external {
        SWAP.fillAll(base, quote, true, amountIn, limit, Claims.None, "x");
    }

    function onFill(Currency input, Currency, uint256 owed, uint256, bytes calldata) external {
        ++calls;
        ERC20(Currency.unwrap(input)).approve(msg.sender, owed);
    }
}

contract NonPayer is IFiller {
    function run(AsyncSwap s, Currency base, Currency quote) external {
        s.fill(base, quote, true, 1e18, type(uint256).max, Claims.None, "x");
    }

    function sell(AsyncSwap s, Currency base, Currency quote) external {
        s.fill(base, quote, false, 1 ether, 0, Claims.None, "x");
    }

    function onFill(Currency, Currency, uint256, uint256, bytes calldata) external {}
}

/// @dev Claims its order before paying for the fill that sold it.
contract EarlyClaimer is IFiller {
    function run(AsyncSwap s, Currency base, Currency quote, uint256 price) external {
        ERC20(Currency.unwrap(base)).approve(address(s), type(uint256).max);
        ERC20(Currency.unwrap(quote)).approve(address(s), type(uint256).max);
        (Order memory order,,) = s.place(base, quote, false, 1e18, price, Claims.None);
        s.fill(base, quote, true, 250e6, price, Claims.None, abi.encode(order));
    }

    function onFill(Currency, Currency, uint256, uint256, bytes calldata data) external {
        AsyncSwap(msg.sender).claim(abi.decode(data, (Order)));
    }
}

/// @dev Turns its own tokens and ETH into PoolManager claims for someone.
contract ClaimsMinter is IUnlockCallback {
    IPoolManager immutable PM;

    constructor(IPoolManager pm) payable {
        PM = pm;
    }

    receive() external payable {}

    function mint(address to, Currency currency, uint256 amount) external {
        PM.unlock(abi.encode(to, currency, amount));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (address to, Currency currency, uint256 amount) = abi.decode(data, (address, Currency, uint256));
        PM.sync(currency);
        if (currency.isAddressZero()) {
            PM.settle{value: amount}();
        } else {
            Token(Currency.unwrap(currency)).mint(address(PM), amount);
            PM.settle();
        }
        PM.mint(to, currency.toId(), amount);
        return "";
    }
}

abstract contract Base is Test {
    uint256 constant P250 = 250e18; // $250 a share: 250e6 / 1e18, times 1e30

    PoolManager pm;
    AsyncSwap swap;
    Token stock;
    Token usdc;
    Currency s;
    Currency u;
    address safe = makeAddr("safe");
    address[] claimants;
    uint256 least; // the minimum USDC value of a waiting order
    address maker = makeAddr("maker");
    address taker = makeAddr("taker");

    function _deploy() internal {
        _deploy(false);
    }

    /// @param eth The base is ETH instead of `stock`.
    function _deploy(bool eth) internal {
        pm = new PoolManager(address(this));
        stock = new Token(18);
        usdc = new Token(6);
        address at =
            address(uint160(uint256(0x91) << 152) | Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG);
        deployCodeTo("AsyncSwap.sol:AsyncSwap", abi.encode(pm, safe, _minimums()), at);
        swap = AsyncSwap(at);
        (s, u) = (Currency.wrap(eth ? address(0) : address(stock)), Currency.wrap(address(usdc)));
        _fund(maker);
        _fund(taker);
    }

    /// @dev None, unless a test sets `least` before `_deploy`.
    function _minimums() internal view returns (Minimum[] memory m) {
        if (least == 0) return new Minimum[](0);
        m = new Minimum[](1);
        m[0] = Minimum(Currency.wrap(address(usdc)), least);
    }

    function _fund(address who) internal {
        vm.deal(who, 1e32);
        stock.mint(who, 1e32);
        usdc.mint(who, 1e32);
        vm.startPrank(who);
        stock.approve(address(swap), type(uint256).max);
        usdc.approve(address(swap), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev Gives `who` claims on both tokens, and lets AsyncSwap spend them.
    function _fundClaims(address who) internal {
        claimants.push(who);
        ClaimsMinter m = new ClaimsMinter(pm);
        vm.deal(address(m), 1e32);
        m.mint(who, s, 1e32);
        m.mint(who, u, 1e32);
        vm.prank(who);
        pm.setOperator(address(swap), true);
    }

    function _claims(Currency c, address who) internal view returns (uint256) {
        return pm.balanceOf(who, c.toId());
    }

    /// @dev ETH to send with an order.
    function _value(bool isBuy, uint256 amount) internal view returns (uint256) {
        return _value(isBuy, amount, Claims.None);
    }

    function _value(bool isBuy, uint256 amount, Claims claims) internal view returns (uint256) {
        return s.isAddressZero() && !isBuy && claims != Claims.Pay && claims != Claims.Both ? amount : 0;
    }

    function _fee(uint256 x) internal pure returns (uint256) {
        return (x * 2 + 9999) / 10_000;
    }

    function _place(address who, bool isBuy, uint256 amount, uint256 price) internal returns (Order memory o) {
        vm.prank(who);
        (o,,) = swap.place{value: _value(isBuy, amount)}(s, u, isBuy, amount, price, Claims.None);
    }

    function _left(Order memory o) internal view returns (uint256 left) {
        (left,) = swap.status(o);
    }
}

contract AsyncSwapTest is Base {
    function setUp() public {
        _deploy();
    }

    function test_fiveMillionInOneFill() public {
        Order memory o = _place(maker, false, 20_000e18, P250);
        uint256 mu = usdc.balanceOf(maker);
        uint256 ts = stock.balanceOf(taker);
        vm.prank(taker);
        (uint256 paid, uint256 received) = swap.fill(s, u, true, type(uint256).max, P250, Claims.None, "");
        assertEq(paid, 5_000_000e6);
        assertEq(received, 19_996e18); // less 0.02%
        assertEq(stock.balanceOf(taker) - ts, 19_996e18);
        swap.claim(o); // anyone
        assertEq(usdc.balanceOf(maker) - mu, 4_999_000e6);
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.claim(o);
        swap.collect(u);
        swap.collect(s);
        assertEq(usdc.balanceOf(safe), 1_000e6);
        assertEq(stock.balanceOf(safe), 4e18);
        assertEq(pm.balanceOf(address(swap), u.toId()) + pm.balanceOf(address(swap), s.toId()), 0);
    }

    /// @dev One $5M order clears a thousand small ones for the price of one.
    function test_oneLargeOrderClearsAThousandSmallOnes() public {
        Order[] memory orders = new Order[](1000);
        for (uint256 i; i < 1000; ++i) {
            orders[i] = _place(maker, false, 20e18, P250);
        }
        uint256 ts = stock.balanceOf(taker);
        Order memory rest = _place(taker, true, 5_000_000e6, P250);
        assertEq(rest.amount, 0, "all traded at once");
        assertEq(stock.balanceOf(taker) - ts, 19_996e18);
        uint256 mu = usdc.balanceOf(maker);
        for (uint256 i; i < 1000; ++i) {
            swap.claim(orders[i]);
        }
        assertEq(usdc.balanceOf(maker) - mu, 4_999_000e6);
    }

    function test_bestPriceThenFirstCome() public {
        Order memory worse = _place(maker, false, 10e18, 251e18);
        Order memory first = _place(maker, false, 10e18, P250);
        Order memory second = _place(maker, false, 10e18, P250);
        Order memory better = _place(maker, false, 10e18, 249.99e18);
        (uint256 price, uint256 amount) = swap.best(s, u, false);
        assertEq(price, 249.99e18);
        assertEq(amount, 10e18);
        vm.prank(taker);
        swap.fill(s, u, true, 2499.9e6 + 3750e6, type(uint256).max, Claims.None, ""); // the better order and 15 shares at $250
        assertEq(_left(better), 0);
        assertEq(_left(first), 0);
        assertEq(_left(second), 5e18);
        assertEq(_left(worse), 10e18);
        assertEq(swap.depth(s, u, false, P250), 5e18);
    }

    function test_sellIntoBuyOrdersBestPriceFirst() public {
        Order memory low = _place(maker, true, 2_490e6, 249e18); // 10 shares
        Order memory high = _place(maker, true, 2_500e6, P250); // 10 shares
        uint256 tu = usdc.balanceOf(taker);
        vm.startPrank(taker);
        (uint256 paid, uint256 received) = swap.fill(s, u, false, 15e18, 249e18, Claims.None, "");
        assertEq(paid, 15e18);
        assertEq(received, 3_745e6 - _fee(3_745e6));
        assertEq(usdc.balanceOf(taker) - tu, received);
        (paid,) = swap.fill(s, u, false, 15e18, 249.01e18, Claims.None, ""); // asks for more than anyone pays now
        vm.stopPrank();
        assertEq(paid, 0);
        assertEq(_left(high), 0);
        assertEq(_left(low), 1_245e6);
        uint256 ms = stock.balanceOf(maker);
        swap.claim(high);
        assertEq(stock.balanceOf(maker) - ms, 10e18 - _fee(10e18));
    }

    function test_whatDoesNotTradeWaits() public {
        _place(maker, false, 10e18, P250);
        _place(maker, false, 10e18, 252e18);
        uint256 tu = usdc.balanceOf(taker);
        Order memory buy = _place(taker, true, 10_000e6, 251e18);
        assertEq(buy.amount, 7_500e6);
        assertEq(tu - usdc.balanceOf(taker), 10_000e6);
        (uint256 price, uint256 amount) = swap.best(s, u, true);
        assertEq(price, 251e18);
        assertEq(amount, 7_500e6);
    }

    function test_cancelReturnsWhatIsLeftAndPaysWhatSold() public {
        uint256 ms = stock.balanceOf(maker);
        uint256 mu = usdc.balanceOf(maker);
        Order memory o = _place(maker, false, 100e18, P250);
        Order memory behind = _place(taker, false, 100e18, P250);
        vm.prank(taker);
        swap.fill(s, u, true, 7_500e6, P250, Claims.None, ""); // 30 shares
        vm.prank(taker);
        vm.expectRevert(AsyncSwap.NotOrderOwner.selector);
        swap.cancel(o, false);
        vm.startPrank(maker);
        swap.cancel(o, false);
        assertEq(ms - stock.balanceOf(maker), 30e18);
        assertEq(usdc.balanceOf(maker) - mu, 7_500e6 - _fee(7_500e6));
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.cancel(o, false);
        vm.stopPrank();
        // The order behind it is now first.
        assertEq(_left(behind), 100e18);
        vm.prank(taker);
        swap.fill(s, u, true, 250e6, P250, Claims.None, "");
        assertEq(_left(behind), 99e18);
    }

    function test_changedTermsAreAnUnknownOrder() public {
        Order memory o = _place(maker, false, 100e18, P250);
        o.amount = 1000e18;
        vm.startPrank(maker);
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.cancel(o, false);
        vm.expectRevert(AsyncSwap.OrderClosed.selector);
        swap.claim(o);
        vm.stopPrank();
    }

    function testFuzz_claimingOftenPaysTheSame(uint128 size, uint256[6] memory parts, uint256 seed) public {
        uint256 price = bound(seed, 100_000, 999_999) * 10 ** 15;
        Order memory o = _place(maker, false, bound(size, 1e12, 1e29), price);
        uint256 before = usdc.balanceOf(maker);
        for (uint256 i; i <= 6 && swap.depth(s, u, false, price) != 0; ++i) {
            vm.prank(taker);
            swap.fill(s, u, true, i == 6 ? type(uint256).max : bound(parts[i], 1, 1e22), price, Claims.None, "");
            if (_left(o) != 0) swap.claim(o);
        }
        swap.claim(o);
        uint256 total = uint256(o.amount) * price / 1e30;
        assertEq(usdc.balanceOf(maker) - before, total - _fee(total));
    }

    function testFuzz_pricesAreOrderedAndExact(uint256 a, uint256 b, uint256 da, uint256 db) public pure {
        a = bound(a, 100_000, 999_999) * 10 ** bound(da, 0, 44);
        b = bound(b, 100_000, 999_999) * 10 ** bound(db, 0, 44);
        for (uint256 i; i < 2; ++i) {
            bool isBuy = i == 1;
            assertEq(Book.toPrice(isBuy, Book.toSlot(isBuy, a)), a);
            assertEq(
                a < b,
                isBuy ? Book.toSlot(true, a) > Book.toSlot(true, b) : Book.toSlot(false, a) < Book.toSlot(false, b)
            );
        }
    }

    function test_reentrancyTakesNothingExtra() public {
        Reenterer r = new Reenterer(swap);
        stock.mint(address(r), 100e18);
        usdc.mint(address(r), 10_000e6);
        _place(maker, false, 100e18, 251e18); // someone else's money in the contract, on both sides
        _place(maker, true, 20_000e6, 249e18);
        r.attack(s, u, P250); // buys 40 of its own 100 shares
        assertEq(stock.balanceOf(address(r)), 100e18 - _fee(40e18));
        assertEq(usdc.balanceOf(address(r)), 10_000e6 - _fee(10_000e6));
        assertEq(pm.balanceOf(address(swap), s.toId()), 100e18 + swap.fees(s));
        assertEq(pm.balanceOf(address(swap), u.toId()), 20_000e6 + swap.fees(u));
    }

    function test_fillerWhoDoesNotPayReverts() public {
        _place(maker, false, 1e18, P250);
        NonPayer n = new NonPayer();
        vm.expectRevert();
        n.run(swap, s, u);
        assertEq(swap.depth(s, u, false, P250), 1e18);
    }

    /// @dev The branches below were found untaken by `concolity coverage`.
    function test_eventsAnIndexerNeeds() public {
        Order memory o = Order(maker, s, u, false, 10e18, P250, false, 1);
        bytes32 id = swap.orderId(o);
        vm.expectEmit(address(swap));
        emit AsyncSwap.OrderPlaced(id, maker, o);
        _place(maker, false, 10e18, P250);
        for (uint256 i = 1; i <= 2; ++i) {
            vm.expectEmit(address(swap));
            emit AsyncSwap.LevelFilled(s, u, taker, false, P250, i * 1e18, i * 250e6);
            vm.prank(taker);
            swap.fill(s, u, true, i * 250e6, P250, Claims.None, "");
            vm.expectEmit(address(swap));
            emit AsyncSwap.OrderClaimed(id, i * 250e6); // since the last claim, not in all
            swap.claim(o);
        }
        vm.expectEmit(address(swap));
        emit AsyncSwap.OrderCancelled(id, 7e18);
        vm.prank(maker);
        swap.cancel(o, false);
    }

    function test_orderNeedsAnOwner() public {
        (Currency a, Currency b) = s < u ? (s, u) : (u, s);
        PoolKey memory key = PoolKey(a, b, 500, 10, IHooks(address(swap)));
        vm.prank(address(pm));
        vm.expectRevert(AsyncSwap.ZeroAddress.selector);
        swap.beforeSwap(maker, key, SwapParams(true, -1e18, 0), abi.encode(address(0), s, P250, false));
        vm.expectRevert(AsyncSwap.ZeroAddress.selector);
        new AsyncSwap(pm, address(0), new Minimum[](0));
    }

    function test_callbackNeedsAContract() public {
        _place(maker, false, 1e18, P250);
        vm.prank(taker); // a wallet: there is no code to call back
        vm.expectRevert();
        swap.fill(s, u, true, 250e6, P250, Claims.None, "x");
        assertEq(swap.depth(s, u, false, P250), 1e18);
    }

    /// @dev Proceeds can't be paid before the filler's money is in, unless others' deposits cover it meanwhile.
    function test_claimBeforeTheFillIsPaid() public {
        EarlyClaimer e = new EarlyClaimer();
        stock.mint(address(e), 1e18);
        usdc.mint(address(e), 250e6);
        vm.expectRevert();
        e.run(swap, s, u, P250);
        _place(maker, true, 1_000e6, 200e18);
        e.run(swap, s, u, P250);
        assertEq(usdc.balanceOf(address(e)), 250e6 - _fee(250e6));
        assertEq(pm.balanceOf(address(swap), u.toId()), 1_000e6 + swap.fees(u));
    }

    /// @dev A token can refuse to pay one maker, as USDC does for a blocked address. Nobody else is affected.
    function test_blockedMakerStopsNobodyElse() public {
        address blocked = makeAddr("blocked");
        _fund(blocked);
        Order memory a = _place(blocked, false, 1e18, P250);
        Order memory b = _place(maker, false, 1e18, P250);
        uint256 net = 250e6 - _fee(250e6);
        vm.mockCallRevert(address(usdc), abi.encodeCall(usdc.transfer, (blocked, net)), "blocked");
        vm.prank(taker);
        (uint256 paid,) = swap.fill(s, u, true, 500e6, P250, Claims.None, "");
        assertEq(paid, 500e6);
        uint256 before = usdc.balanceOf(maker);
        swap.claim(b);
        assertEq(usdc.balanceOf(maker) - before, net);
        vm.expectRevert();
        swap.claim(a);
        vm.clearMockedCalls(); // unblocked later: the money is still there
        before = usdc.balanceOf(blocked);
        swap.claim(a);
        assertEq(usdc.balanceOf(blocked) - before, net);
    }

    /// @dev A level's total is the first number to overflow, so the checks on the tree's sums can't fire. A full level
    ///      refuses new orders and nothing else.
    function test_fullLevelStillFillsAndCancels() public {
        uint256 most = uint128(type(int128).max);
        stock.mint(maker, 4 * most);
        uint256 price = 1e30; // one for one
        Order memory a = _place(maker, false, most, price);
        Order memory b = _place(maker, false, most, price);
        _place(maker, false, 1, price); // 2^128 - 1 in all
        vm.prank(maker);
        vm.expectRevert(stdError.arithmeticError);
        swap.place(s, u, false, 1, price, Claims.None);
        vm.prank(maker);
        swap.cancel(a, false);
        assertEq(_left(b), most);
        vm.prank(taker);
        (, uint256 received) = swap.fill(s, u, true, 10, price, Claims.None, "");
        assertGt(received, 0);
        assertLt(_left(b), most);
    }

    function test_badInputs() public {
        vm.startPrank(maker);
        vm.expectRevert(AsyncSwap.OrderTooSmall.selector);
        swap.place(s, u, false, 0, P250, Claims.None);
        vm.expectRevert(AsyncSwap.WrongValue.selector);
        swap.place{value: 1}(s, u, false, 1, P250, Claims.None);
        vm.expectRevert(AsyncSwap.WrongValue.selector);
        swap.fill{value: 1}(s, u, true, 1, P250, Claims.None, "");
        vm.expectRevert(AsyncSwap.AmountTooLarge.selector);
        swap.place(s, u, false, 1 << 127, P250, Claims.None);
        vm.expectRevert(AsyncSwap.AmountTooLarge.selector);
        swap.place(s, u, false, 1e30, 1e45, Claims.None); // it would be owed too much
        uint256[4] memory prices = [uint256(0), 99_999, 1e50, 250.0001e18];
        for (uint256 i; i < 4; ++i) {
            vm.expectRevert(Book.InvalidPrice.selector);
            swap.place(s, u, false, 1, prices[i], Claims.None);
        }
        stock.setTransferFee(100);
        vm.expectRevert(AsyncSwap.WrongAmountArrived.selector);
        swap.place(s, u, false, 1e18, P250, Claims.None);
        stock.setTransferFee(0);
        (uint256 paid, uint256 received) = swap.fill(s, u, true, 1e18, P250, Claims.None, "x");
        assertEq(paid + received, 0, "nothing to fill is not an error");
        swap.place(s, u, false, 1e18, P250, Claims.None);
        (paid,) = swap.fill(s, u, true, 1e18, P250 - 1, Claims.None, "");
        assertEq(paid, 0, "worse than the limit");
        usdc.mint(address(pm), 1e30); // other people's money in the PoolManager must not cover the gap
        usdc.setTransferFee(100);
        vm.expectRevert(AsyncSwap.WrongAmountArrived.selector);
        swap.fill(s, u, true, 1e18, P250, Claims.None, "");
        vm.expectRevert(AsyncSwap.NotPoolManager.selector);
        swap.unlockCallback("");
        PoolKey memory key;
        SwapParams memory p;
        vm.expectRevert(AsyncSwap.NotPoolManager.selector);
        swap.beforeSwap(maker, key, p, "");
        vm.stopPrank();

        vm.expectRevert(AsyncSwap.SameCurrency.selector);
        swap.place(s, s, true, 1e18, 1e30, Claims.None);
        vm.expectRevert(AsyncSwap.SameCurrency.selector);
        swap.fill(s, s, true, 1e18, 1e30, Claims.None, "");
    }

    function test_fillAllTakesEverythingAcrossPrices() public {
        Order memory first = _place(maker, false, 10e18, P250);
        Order memory second = _place(maker, false, 10e18, 252e18);
        vm.prank(taker);
        (uint256 paid, uint256 received) = swap.fillAll(s, u, true, 2_500e6 + 1_260e6, 252e18, Claims.None, "");
        assertEq(paid, 3_760e6);
        assertEq(received, 15e18 - _fee(15e18));
        assertEq(_left(first), 0);
        assertEq(_left(second), 5e18);
    }

    function test_fillAllOrNothing() public {
        // An empty book, whatever the limit.
        _cannotFillAll(true, 250e6, type(uint256).max);
        _cannotFillAll(false, 1e18, 0);

        Order memory cheap = _place(maker, false, 10e18, P250);
        Order memory dear = _place(maker, false, 10e18, 252e18);
        _cannotFillAll(true, 2_500e6 + 1, P250); // one unit more than waits within the limit
        _cannotFillAll(true, 2_500e6 + 2_520e6 + 1, type(uint256).max); // one unit more than waits at all
        _cannotFillAll(true, 250e6, P250 - 1);
        _cannotFillAll(true, 0, P250);
        assertEq(_left(cheap), 10e18);
        assertEq(_left(dear), 10e18);
        assertEq(swap.fees(s), 0);

        vm.prank(taker);
        (uint256 paid,) = swap.fillAll(s, u, true, 2_500e6, P250, Claims.None, "");
        assertEq(paid, 2_500e6);
    }

    function _cannotFillAll(bool isBuy, uint256 amount, uint256 limit) internal {
        vm.prank(taker);
        vm.expectRevert(AsyncSwap.NotAllFilled.selector);
        swap.fillAll(s, u, isBuy, amount, limit, Claims.None, "");
    }

    /// @dev One unit of USDC is worth 4e9 units of stock at $250, so less than that can't trade and isn't taken.
    function test_fillAllLeavesLessThanOneUnit() public {
        _place(maker, true, 2_500e6, P250);
        uint256 had = stock.balanceOf(taker);
        vm.prank(taker);
        (uint256 paid,) = swap.fillAll(s, u, false, 10e18 + 4e9 - 1, P250, Claims.None, "");
        assertEq(paid, 10e18);
        assertEq(had - stock.balanceOf(taker), 10e18);

        _place(maker, true, 2_500e6, P250);
        _cannotFillAll(false, 10e18 + 4e9, P250);
        _cannotFillAll(false, 4e9 - 1, P250); // too little to trade at all
    }

    function test_fillAllStopsAtMaxLevels() public {
        uint256 levels = swap.MAX_LEVELS();
        for (uint256 i; i <= levels; ++i) {
            _place(maker, true, 1e6, P250 - i * 1e15);
        }
        _cannotFillAll(false, 100e18, 0);
        vm.prank(taker);
        (uint256 paid,) = swap.fill(s, u, false, 100e18, 0, Claims.None, "");
        assertGt(paid, 0);
    }

    function test_fillAllRefusesTooLargeAnAmount() public {
        _place(maker, false, 10e18, P250);
        vm.prank(taker);
        vm.expectRevert(AsyncSwap.AmountTooLarge.selector);
        swap.fillAll(s, u, true, type(uint256).max, P250, Claims.None, "");
    }

    /// @dev Nothing is sent to the filler, and its callback doesn't run, unless everything traded.
    function test_flashFillAll() public {
        _place(maker, false, 10e18, P250);
        AllFiller filler = new AllFiller(swap);
        usdc.mint(address(filler), 2_500e6);
        vm.expectRevert(AsyncSwap.NotAllFilled.selector);
        filler.run(s, u, 2_500e6 + 1, P250);
        filler.run(s, u, 2_500e6, P250);
        assertEq(filler.calls(), 1);
        assertEq(stock.balanceOf(address(filler)), 10e18 - _fee(10e18));
    }

    /// @dev The point of the design. Execution gas of the match itself, from a cold start.
    function test_fillCostDoesNotGrowWithOrders() public {
        uint256[4] memory sizes = [uint256(1), 10, 100, 1000];
        uint256[4] memory gas;
        for (uint256 i; i < 4; ++i) {
            uint256 price = P250 - i * 1e18;
            for (uint256 j; j < sizes[i]; ++j) {
                _place(maker, false, 1e18, price);
            }
            vm.cool(address(swap));
            vm.prank(taker);
            uint256 before = gasleft();
            swap.fill(s, u, true, type(uint128).max, price, Claims.None, "");
            gas[i] = before - gasleft();
            emit log_named_uint(string.concat("fill, orders = ", vm.toString(sizes[i])), gas[i]);
            assertEq(swap.depth(s, u, false, price), 0);
        }
        assertApproxEqAbs(gas[3], gas[1], 3_000);
    }
}

contract HookTest is Base {
    uint256 constant P1 = 1e30;
    PoolKey key;
    PoolSwapTest router;

    function setUp() public {
        _deploy();
        (Currency a, Currency b) = s < u ? (s, u) : (u, s);
        key = PoolKey(a, b, 3000, 60, IHooks(address(swap)));
        pm.initialize(key, TickMath.getSqrtPriceAtTick(0));
        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(pm);
        router = new PoolSwapTest(pm);
        stock.mint(address(this), 1e30);
        usdc.mint(address(this), 1e30);
        stock.approve(address(lp), type(uint256).max);
        usdc.approve(address(lp), type(uint256).max);
        stock.approve(address(router), type(uint256).max);
        usdc.approve(address(router), type(uint256).max);
        lp.modifyLiquidity(key, ModifyLiquidityParams(-887220, 887220, 1e24, 0), "");
    }

    function _swap(bool sell, int256 amount, bytes memory data) internal returns (BalanceDelta) {
        bool zeroForOne = (sell ? s : u) == key.currency0;
        uint160 limit = zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;
        return router.swap(key, SwapParams(zeroForOne, amount, limit), PoolSwapTest.TestSettings(false, false), data);
    }

    function test_swapWithHookDataIsAnOrder() public {
        _place(taker, true, 49.5e18, 0.99e30); // buys 50
        uint256 before = stock.balanceOf(address(this));
        uint256 out = usdc.balanceOf(address(this));
        uint256 mu = usdc.balanceOf(maker);
        _swap(true, -100e18, abi.encode(maker, s, 0.98e30, false));
        assertEq(before - stock.balanceOf(address(this)), 100e18);
        assertEq(usdc.balanceOf(address(this)), out, "the owner is paid, not the swapper");
        assertEq(usdc.balanceOf(maker) - mu, 49.5e18 - _fee(49.5e18), "half traded at the better price");
        Order memory o = Order(maker, s, u, false, 50e18, 0.98e30, false, 1);
        assertEq(_left(o), 50e18);
        vm.prank(maker);
        swap.cancel(o, false);
        assertEq(pm.balanceOf(address(swap), s.toId()), swap.fees(s) + 50e18); // the taker's unclaimed shares
        // A buy, from the other side.
        _swap(false, -100e18, abi.encode(maker, s, 0.9e30, false));
        assertEq(_left(Order(maker, s, u, true, 100e18, 0.9e30, false, 1)), 100e18);
        vm.expectRevert();
        _swap(true, 100e18, abi.encode(maker, s, P1, false)); // exact output can't be an order
        vm.expectRevert();
        _swap(true, -100e18, abi.encode(maker, address(this), P1, false)); // a token that isn't in the pool
    }

    function test_swapWithoutHookDataUsesThePool() public {
        uint256 out = usdc.balanceOf(address(this));
        _swap(true, -100e18, "");
        assertApproxEqRel(usdc.balanceOf(address(this)) - out, 99.7e18, 0.001e18);
    }

    function test_poolLiquidityFillsOrders() public {
        Order memory a = _place(maker, false, 30e18, 0.98e30);
        Order memory b = _place(maker, false, 70e18, 0.99e30);
        PoolFiller f = new PoolFiller(swap);
        f.run(s, u, true, 59.1e18, P1, key); // 30 at 0.98 and 30 at 0.99
        assertEq(_left(a), 0);
        assertEq(_left(b), 40e18);
        assertGt(usdc.balanceOf(address(f)), 0, "profit with no money of its own");
    }
}

/// @dev Random orders, fills, claims and cancels, next to a plain book that fills orders one at a time.
contract Handler is Base {
    struct Plain {
        Order order;
        uint256 left;
        bool open;
    }

    Plain[] book;
    address[3] who;
    uint256 public actions;
    uint256 public allFilled;
    uint256 public allRefused;
    uint256 lastPrice; // the last one `_plainMatch` reached
    mapping(bool => uint256) public crossed;
    mapping(bool => mapping(uint256 => uint32)) placed;

    constructor(bool eth) {
        least = 1e6;
        _deploy(eth);
        who = [maker, taker, makeAddr("third")];
        _fund(who[2]);
        for (uint256 i; i < 3; ++i) {
            _fundClaims(who[i]);
        }
    }

    /// @dev `kind` also picks how an action pays and is paid.
    function _mode(uint256 kind) internal pure returns (Claims) {
        return Claims((kind / 8) % 4);
    }

    function _price(uint256 p) internal pure returns (uint256) {
        return (247 + p % 7) * 1e18 + (p % 3) * 0.01e18;
    }

    function _amount(bool ofQuote, uint256 a, uint256 kind) internal pure returns (uint256) {
        if (kind % 8 == 0) return bound(a, 1, 1000); // dust
        return ofQuote ? bound(a, 1, 1e12) : bound(a, 1, 4e21);
    }

    /// @dev Best price, then first come. Orders are stored in the order they came.
    function _plainMatch(bool isBuy, uint256 budget, uint256 limit) internal returns (uint256 paid, uint256 received) {
        while (true) {
            uint256 at;
            uint256 level;
            for (uint256 i; i < book.length; ++i) {
                Order storage o = book[i].order;
                if (!book[i].open || book[i].left == 0 || o.isBuy == isBuy) continue;
                if (isBuy ? o.price > limit : o.price < limit) continue;
                if (at == 0 || (isBuy ? o.price < book[at - 1].order.price : o.price > book[at - 1].order.price)) {
                    at = i + 1;
                    level = 0;
                }
                if (o.price == book[at - 1].order.price) level += book[i].left;
            }
            if (at == 0) return (paid, received);
            uint256 price = book[at - 1].order.price;
            lastPrice = price;
            uint256 want = isBuy ? (budget - paid) * 1e30 / price : (budget - paid) * price / 1e30;
            if (want > level) want = level;
            if (want == 0) return (paid, received);
            paid += isBuy ? (want * price + 1e30 - 1) / 1e30 : (want * 1e30 + price - 1) / price;
            received += want;
            for (uint256 i = at - 1; want != 0; ++i) {
                if (!book[i].open || book[i].order.isBuy == isBuy || book[i].order.price != price) continue;
                uint256 x = want < book[i].left ? want : book[i].left;
                book[i].left -= x;
                want -= x;
            }
        }
    }

    function place(uint256 w, bool isBuy, uint256 a, uint256 p, uint256 kind) external {
        Claims claims = _mode(kind);
        Order memory want = Order(who[w % 3], s, u, isBuy, 0, _price(p), _receives(claims), 0);
        uint256 amount = _amount(isBuy, a, kind);
        (uint256 paid, uint256 gross) = _plainMatch(isBuy, amount, want.price);
        uint256 back = amount - paid;
        // An order waits for at least `least` USDC, whichever side it is on.
        if ((isBuy ? back : back * want.price / 1e30) >= least) {
            (want.amount, want.index) = (uint128(back), ++placed[isBuy][want.price]);
            book.push(Plain(want, back, true)); // before the call, which can call its owner
            back = 0;
        } else if (paid == 0) {
            vm.prank(want.owner);
            vm.expectRevert(AsyncSwap.OrderTooSmall.selector);
            swap.place{value: _value(isBuy, amount, claims)}(s, u, isBuy, amount, want.price, claims);
            return;
        }
        _placeAs(want, amount, claims, back, gross - _fee(gross));
        if (paid != 0) ++crossed[isBuy];
        ++actions;
    }

    function _receives(Claims claims) internal pure returns (bool) {
        return claims == Claims.Receive || claims == Claims.Both;
    }

    /// @dev `want` should be left waiting, and `back` and `out` returned and received.
    function _placeAs(Order memory want, uint256 amount, Claims claims, uint256 back, uint256 out) internal {
        uint256[4] memory had = _balances(want.owner);
        vm.prank(want.owner);
        (Order memory o, uint256 received, uint256 returned) =
            swap.place{value: _value(want.isBuy, amount, claims)}(s, u, want.isBuy, amount, want.price, claims);
        assertEq(abi.encode(o), abi.encode(want), "place: order");
        assertEq(received, out, "place: received");
        assertEq(returned, back, "place: returned");
        _moved(want.owner, had, want.isBuy, amount - back, received, claims);
    }

    /// @dev Base and quote, then claims on base and quote.
    function _balances(address by) internal view returns (uint256[4] memory) {
        return [s.balanceOf(by), u.balanceOf(by), _claims(s, by), _claims(u, by)];
    }

    /// @dev Exactly `cost` and `received` have moved since `had`, each in the form asked for and no other.
    function _moved(address by, uint256[4] memory had, bool isBuy, uint256 cost, uint256 received, Claims claims)
        internal
        view
        virtual
    {
        uint256 payAt = (isBuy ? 1 : 0) + (claims == Claims.Pay || claims == Claims.Both ? 2 : 0);
        uint256 receiveAt = (isBuy ? 0 : 1) + (claims == Claims.Receive || claims == Claims.Both ? 2 : 0);
        had[payAt] -= cost;
        had[receiveAt] += received;
        uint256[4] memory has = _balances(by);
        for (uint256 i; i < 4; ++i) {
            assertEq(has[i], had[i], "what moved");
        }
    }

    function fill(uint256 w, bool isBuy, uint256 a, uint256 p, uint256 kind) external {
        uint256 amount = _amount(isBuy, a, kind);
        (uint256 paid, uint256 gross) = _plainMatch(isBuy, amount, _price(p));
        (uint256 cost, uint256 received) = _fillAs(who[w % 3], isBuy, amount, _price(p), _mode(kind));
        assertEq(cost, paid, "fill: paid");
        assertEq(received, gross - _fee(gross), "fill: received");
        ++actions;
    }

    /// @dev Everything trades, up to less than one unit's worth, or nothing changes.
    function fillAll(uint256 w, bool isBuy, uint256 a, uint256 p, uint256 kind) external {
        uint256 amount = _amount(isBuy, a, kind);
        (uint256 paid, uint256 gross) = _plainMatchAll(isBuy, amount, _price(p));
        _fillAllAs(who[w % 3], isBuy, amount, _price(p), _mode(kind), paid, gross - _fee(gross));
        ++actions;
    }

    /// @dev Zeros, and the plain book as it was, if not everything trades.
    function _plainMatchAll(bool isBuy, uint256 amount, uint256 limit) internal returns (uint256 paid, uint256 gross) {
        uint256[] memory left = new uint256[](book.length);
        for (uint256 i; i < left.length; ++i) {
            left[i] = book[i].left;
        }
        (paid, gross) = _plainMatch(isBuy, amount, limit);
        uint256 rest = amount - paid;
        if (paid != 0 && (isBuy ? rest * 1e30 < lastPrice : rest * lastPrice < 1e30)) return (paid, gross);
        for (uint256 i; i < left.length; ++i) {
            book[i].left = left[i];
        }
        return (0, 0);
    }

    function _fillAllAs(address by, bool isBuy, uint256 amount, uint256 limit, Claims claims, uint256 paid, uint256 out)
        internal
    {
        uint256[4] memory had = _balances(by);
        uint256 value = _value(isBuy, amount, claims);
        if (paid == 0) vm.expectRevert(AsyncSwap.NotAllFilled.selector);
        vm.prank(by);
        (uint256 cost, uint256 received) = swap.fillAll{value: value}(s, u, isBuy, amount, limit, claims, "");
        if (paid == 0) {
            ++allRefused;
            (cost, received) = (0, 0); // a call expected to revert returns nothing
        } else {
            ++allFilled;
        }
        assertEq(cost, paid, "fillAll: paid");
        assertEq(received, out, "fillAll: received");
        _moved(by, had, isBuy, cost, received, claims);
    }

    /// @dev Also checks that exactly what `fill` reports has moved, after any refund.
    function _fillAs(address by, bool isBuy, uint256 amount, uint256 limit, Claims claims)
        internal
        returns (uint256 cost, uint256 received)
    {
        uint256[4] memory had = _balances(by);
        vm.prank(by);
        (cost, received) = swap.fill{value: _value(isBuy, amount, claims)}(s, u, isBuy, amount, limit, claims, "");
        _moved(by, had, isBuy, cost, received, claims);
    }

    function claim(uint256 i) external {
        if (book.length == 0 || !book[i %= book.length].open) return;
        bool done = book[i].left == 0; // a payout can call its owner, who can trade again before it returns
        Order memory o = book[i].order;
        (, uint256 due) = swap.status(o);
        uint256[4] memory had = _balances(o.owner);
        swap.claim(o);
        _paidOut(o, o.receiveClaims, had, 0, due);
        if (done) book[i].open = false;
        ++actions;
    }

    function cancel(uint256 i) external {
        cancelAs(i, (i % 2 + actions) % 2 == 0);
    }

    function cancelAs(uint256 i, bool asClaims) public {
        if (book.length == 0 || !book[i %= book.length].open) return;
        Order memory o = book[i].order;
        (, uint256 due) = swap.status(o);
        uint256 left = book[i].left;
        book[i].left = 0; // out of the book before the payout, which can call its owner
        uint256[4] memory had = _balances(o.owner);
        vm.prank(o.owner);
        swap.cancel(o, asClaims);
        _paidOut(o, asClaims, had, left, due);
        book[i].open = false;
        ++actions;
    }

    /// @dev The owner got `left` of what they deposited and `due` of what it bought, in the form asked for.
    function _paidOut(Order memory o, bool asClaims, uint256[4] memory had, uint256 left, uint256 due)
        internal
        view
        virtual
    {
        uint256 at = asClaims ? 2 : 0;
        had[at] += o.isBuy ? due : left;
        had[at + 1] += o.isBuy ? left : due;
        uint256[4] memory has = _balances(o.owner);
        for (uint256 i; i < 4; ++i) {
            assertEq(has[i], had[i], "paid out");
        }
    }

    function redeem(uint256 w, bool base, uint256 a) external {
        Currency c = base ? s : u;
        address by = who[w % 3];
        a = bound(a, 0, _claims(c, by) / 100);
        uint256 had = c.balanceOf(by);
        uint256 hadClaims = _claims(c, by);
        vm.prank(by);
        swap.redeem(c, a);
        assertEq(c.balanceOf(by) - had, a, "redeemed");
        assertEq(hadClaims - _claims(c, by), a, "claims spent");
    }

    function collect(bool stockSide) external {
        swap.collect(stockSide ? s : u);
    }

    /// @dev Every order stands where the plain book says, and every claim the contract holds is accounted for.
    function check() external view {
        uint256 ds = swap.fees(s);
        uint256 du = swap.fees(u);
        uint256 bid;
        uint256 ask = type(uint256).max;
        for (uint256 i; i < book.length; ++i) {
            if (!book[i].open) continue;
            Order memory o = book[i].order;
            (uint256 left, uint256 claimable) = swap.status(o);
            assertEq(left, book[i].left, "left");
            // `claimable` is after the maker's fee, which is also held.
            if (o.isBuy) (du, ds) = (du + left, ds + claimable);
            else (ds, du) = (ds + left, du + claimable);
            if (left == 0) continue;
            if (o.isBuy && o.price > bid) bid = o.price;
            if (!o.isBuy && o.price < ask) ask = o.price;
        }
        (uint256 b,) = swap.best(s, u, true);
        (uint256 a,) = swap.best(s, u, false);
        assertEq(b, bid, "best bid");
        assertEq(a, ask == type(uint256).max ? 0 : ask, "best ask");
        assertLt(bid, ask, "crossed book");
        assertGe(pm.balanceOf(address(swap), s.toId()), ds, "stock claims");
        assertGe(pm.balanceOf(address(swap), u.toId()), du, "usdc claims");
        assertEq(address(swap).balance, 0, "ETH kept");
    }

    /// @dev Everyone can always leave, and nothing but rounding stays behind.
    function exitAll() external {
        for (uint256 i; i < book.length; ++i) {
            if (!book[i].open) continue;
            vm.prank(book[i].order.owner);
            swap.cancel(book[i].order, false);
        }
        swap.collect(s);
        swap.collect(u);
        // Each payment and each claim rounds by less than one unit of its token.
        assertLe(pm.balanceOf(address(swap), s.toId()), 25 * (actions + 1), "stock left");
        assertLe(pm.balanceOf(address(swap), u.toId()), 25 * (actions + 1), "usdc left");
        uint256 cs = _claims(s, address(swap));
        uint256 cu = _claims(u, address(swap));
        for (uint256 i; i < claimants.length; ++i) {
            (cs, cu) = (cs + _claims(s, claimants[i]), cu + _claims(u, claimants[i]));
        }
        assertEq(s.balanceOf(address(pm)), cs, "every claim is backed");
        assertEq(u.balanceOf(address(pm)), cu, "every claim is backed");
    }
}

contract AsyncSwapInvariants is Test {
    Handler h;

    function _eth() internal pure virtual returns (bool) {
        return false;
    }

    function setUp() public {
        h = new Handler(_eth());
        targetContract(address(h));
        bytes4[] memory f = new bytes4[](8);
        (f[0], f[1], f[2]) = (h.place.selector, h.place.selector, h.fill.selector);
        (f[3], f[4], f[5]) = (h.claim.selector, h.cancel.selector, h.collect.selector);
        (f[6], f[7]) = (h.redeem.selector, h.fillAll.selector);
        targetSelector(FuzzSelector(address(h), f));
    }

    function invariant_matchesAPlainBook() public view {
        h.check();
    }

    function afterInvariant() public {
        h.exitAll();
    }
}

contract AsyncSwapEthInvariants is AsyncSwapInvariants {
    function _eth() internal pure override returns (bool) {
        return true;
    }
}

/// @dev Refuses ETH.
contract NoReceive {
    function fill(AsyncSwap swap, Currency quote, uint256 price) external payable {
        swap.fill{value: msg.value}(Currency.wrap(address(0)), quote, false, msg.value, price, Claims.None, "");
    }
}

contract EthTest is Base {
    function setUp() public {
        _deploy(true);
    }

    function test_sellEthAndBuyItBack() public {
        uint256 had = maker.balance;
        Order memory o = _place(maker, false, 10 ether, P250);
        assertEq(had - maker.balance, 10 ether);
        uint256 te = taker.balance;
        vm.prank(taker);
        swap.fill(s, u, true, 1_000e6, P250, Claims.None, "");
        assertEq(taker.balance - te, 4 ether - _fee(4 ether));
        vm.prank(maker);
        swap.cancel(o, false);
        assertEq(had - maker.balance, 4 ether);
        swap.collect(s);
        assertEq(safe.balance, _fee(4 ether));
        assertEq(address(pm).balance + address(swap).balance, 0);
    }

    function test_whatDoesNotTradeIsRefunded() public {
        Order memory o = _place(maker, true, 1_000e6, P250); // buys 4
        uint256 te = taker.balance;
        vm.prank(taker);
        (uint256 paid,) = swap.fill{value: 10 ether}(s, u, false, 10 ether, P250, Claims.None, "");
        assertEq(paid, 4 ether);
        assertEq(te - taker.balance, 4 ether);
        vm.prank(taker);
        swap.fill{value: 10 ether}(s, u, false, 10 ether, P250, Claims.None, ""); // nothing left: all of it comes back
        assertEq(te - taker.balance, 4 ether);
        uint256 me = maker.balance;
        swap.claim(o);
        assertEq(maker.balance - me, 4 ether - _fee(4 ether));
    }

    function test_wrongValueOrRefusedRefundReverts() public {
        _place(maker, true, 1_000e6, P250);
        vm.startPrank(taker);
        bytes4 wrong = AsyncSwap.WrongValue.selector;
        vm.expectRevert(wrong);
        swap.place(s, u, false, 1 ether, P250, Claims.None);
        vm.expectRevert(wrong);
        swap.place{value: 2 ether}(s, u, false, 1 ether, P250, Claims.None);
        vm.expectRevert(wrong);
        swap.place{value: 1}(s, u, true, 1e6, P250, Claims.None); // pays in USDC
        vm.expectRevert(wrong);
        swap.fill{value: 1 ether}(s, u, false, 2 ether, P250, Claims.None, "");
        vm.expectRevert(wrong);
        swap.fill{value: 1 ether}(s, u, false, 1 ether, P250, Claims.None, "x"); // a flash fill pays in its callback
        NoReceive n = new NoReceive();
        vm.expectRevert(AsyncSwap.RefundFailed.selector);
        n.fill{value: 5 ether}(swap, u, P250); // only 4 trade
        n.fill{value: 4 ether}(swap, u, P250);
    }

    /// @dev Inside a caller's own unlock, where it had begun to pay the PoolManager in another token.
    function test_payEthWhileAnotherTokenIsSynced() public {
        vm.deal(address(this), 1 ether);
        pm.unlock("");
        assertEq(swap.depth(s, u, false, P250), 1 ether);
    }

    function unlockCallback(bytes calldata) external returns (bytes memory) {
        pm.sync(u);
        swap.place{value: 1 ether}(s, u, false, 1 ether, P250, Claims.None);
        return "";
    }

    function test_nothingElseAcceptsEth() public {
        Order memory o = _place(maker, false, 1 ether, P250);
        PoolKey memory key;
        SwapParams memory p;
        bytes[9] memory calls = [
            bytes(""),
            abi.encodeCall(swap.claim, (o)),
            abi.encodeCall(swap.cancel, (o, false)),
            abi.encodeCall(swap.collect, (s)),
            abi.encodeCall(swap.status, (o)),
            abi.encodeCall(swap.best, (s, u, false)),
            abi.encodeCall(swap.depth, (s, u, false, P250)),
            abi.encodeCall(swap.beforeSwap, (maker, key, p, "")),
            abi.encodeCall(swap.unlockCallback, (""))
        ];
        for (uint256 i; i < calls.length; ++i) {
            vm.prank(i == 2 ? maker : i > 6 ? address(pm) : taker);
            vm.deal(address(pm), 2 ether);
            (bool ok,) = address(swap).call{value: 1}(calls[i]);
            assertFalse(ok, vm.toString(i));
        }
    }

    function test_flashFillMustPayItsEth() public {
        _place(maker, true, 1_000e6, P250);
        _place(maker, false, 100 ether, 260e18); // others' ETH must not cover it
        NonPayer n = new NonPayer();
        vm.expectRevert(IPoolManager.CurrencyNotSettled.selector);
        n.sell(swap, s, u);
    }

    function test_ethPool() public {
        PoolKey memory key = PoolKey(s, u, 3000, 60, IHooks(address(swap)));
        pm.initialize(key, TickMath.getSqrtPriceAtTick(0));
        PoolModifyLiquidityTest lp = new PoolModifyLiquidityTest(pm);
        PoolSwapTest router = new PoolSwapTest(pm);
        _fund(address(this));
        usdc.approve(address(lp), type(uint256).max);
        usdc.approve(address(router), type(uint256).max);
        lp.modifyLiquidity{value: 1e25}(key, ModifyLiquidityParams(-887220, 887220, 1e24, 0), "");

        // A swap of ETH becomes an order.
        SwapParams memory sell = SwapParams(true, -100 ether, TickMath.MIN_SQRT_PRICE + 1);
        bytes memory hookData = abi.encode(maker, s, 0.99e30, false);
        router.swap{value: 100 ether}(key, sell, PoolSwapTest.TestSettings(false, false), hookData);
        Order memory o = Order(maker, s, u, false, 100 ether, 0.99e30, false, 1);
        assertEq(_left(o), 100 ether);

        // The pool's USDC buys it, with no money of the filler's own.
        PoolFiller f = new PoolFiller(swap);
        f.run(s, u, true, 59.4e18, 1e30, key);
        assertEq(_left(o), 40 ether);
        assertGt(usdc.balanceOf(address(f)), 0);
    }

    receive() external payable {}
}

contract ClaimsTest is Base {
    function setUp() public {
        _deploy(true);
        _fundClaims(maker);
        _fundClaims(taker);
    }

    /// @dev Nothing but the PoolManager's claim balances is touched: no token, no ETH, no unlock, no one's code.
    function test_claimsAloneMoveNothingElse() public {
        vm.expectCall(address(pm), abi.encodeWithSelector(pm.unlock.selector), 0);
        vm.expectCall(address(usdc), "", 0);
        uint256 eth = maker.balance + taker.balance;
        vm.startPrank(maker);
        (Order memory o,,) = swap.place(s, u, false, 10 ether, P250, Claims.Both);
        vm.stopPrank();
        uint256 had = _claims(u, maker);
        vm.prank(taker);
        (uint256 paid, uint256 received) = swap.fill(s, u, true, 1_000e6, P250, Claims.Both, "");
        assertEq(paid, 1_000e6);
        assertEq(received, 4 ether - _fee(4 ether));
        swap.claim(o); // by anyone: still paid in claims, because the order says so
        assertEq(_claims(u, maker) - had, 1_000e6 - _fee(1_000e6));
        vm.prank(maker);
        swap.cancel(o, true);
        assertEq(_claims(s, maker), 1e32 - 4 ether);
        assertEq(maker.balance + taker.balance, eth);
    }

    function test_approvalIsNeededAndOnlyYourOwn() public {
        address other = makeAddr("other");
        vm.startPrank(maker);
        pm.setOperator(address(swap), false);
        vm.expectRevert(stdError.arithmeticError);
        swap.place(s, u, false, 1 ether, P250, Claims.Pay);
        vm.expectRevert(stdError.arithmeticError);
        swap.redeem(s, 1 ether);
        pm.approve(address(swap), s.toId(), 1 ether); // an exact approval is enough
        swap.place(s, u, false, 1 ether, P250, Claims.Pay);
        assertEq(pm.allowance(maker, address(swap), s.toId()), 0);
        pm.setOperator(address(swap), true);
        vm.stopPrank();
        vm.startPrank(other); // the maker's approval is no use to anyone else
        vm.expectRevert(stdError.arithmeticError);
        swap.redeem(s, 1);
        vm.expectRevert(stdError.arithmeticError);
        swap.place(s, u, false, 1 ether, P250, Claims.Pay);
        vm.expectRevert(stdError.arithmeticError);
        swap.fill(s, u, true, 250e6, P250, Claims.Pay, "");
    }

    function test_payingInClaimsTakesNoEth() public {
        _place(maker, true, 1_000e6, P250);
        vm.startPrank(taker);
        vm.expectRevert(AsyncSwap.WrongValue.selector);
        swap.place{value: 1 ether}(s, u, false, 1 ether, P250, Claims.Pay);
        vm.expectRevert(AsyncSwap.WrongValue.selector);
        swap.fill{value: 1 ether}(s, u, false, 1 ether, P250, Claims.Both, "");
        vm.expectRevert(AsyncSwap.WrongValue.selector);
        swap.fill(s, u, false, 1 ether, P250, Claims.Receive, "");
    }

    /// @dev A contract that refuses ETH can still sell for it, and redeem is the only step that fails.
    function test_receiverThatRefusesEth() public {
        address refuses = address(new NoReceive());
        usdc.mint(refuses, 1_000e6);
        _place(maker, false, 4 ether, P250);
        vm.startPrank(refuses);
        usdc.approve(address(swap), type(uint256).max);
        vm.expectRevert();
        swap.fill(s, u, true, 1_000e6, P250, Claims.None, "");
        swap.fill(s, u, true, 1_000e6, P250, Claims.Receive, "");
        assertEq(_claims(s, refuses), 4 ether - _fee(4 ether));
        pm.setOperator(address(swap), true);
        vm.expectRevert();
        swap.redeem(s, 1 ether);
    }

    /// @dev Flash fills ETH for claims inside the PoolManager: the filler is paid in claims and pays in claims.
    function test_flashFillInClaims() public {
        Order memory o = _place(maker, true, 1_000e6, P250);
        ClaimsFiller f = new ClaimsFiller(swap);
        vm.expectRevert(); // no approval, and nothing to pay with
        f.run(s, u, false, 4 ether, P250, false);
        vm.deal(address(f), 4 ether);
        f.run(s, u, false, 4 ether, P250, true);
        assertEq(_claims(u, address(f)), 1_000e6 - _fee(1_000e6));
        assertEq(address(f).balance + usdc.balanceOf(address(f)), 0);
        assertEq(_left(o), 0);
    }

    function test_hookedOrderPaysItsOwnerInClaims() public {
        _place(taker, true, 1_000e6, P250);
        PoolKey memory key = PoolKey(s, u, 500, 10, IHooks(address(swap)));
        pm.initialize(key, 1 << 96);
        PoolSwapTest router = new PoolSwapTest(pm);
        uint256 had = _claims(u, maker);
        uint256 tokens = usdc.balanceOf(maker);
        router.swap{value: 10 ether}(
            key,
            SwapParams(true, -10 ether, TickMath.MIN_SQRT_PRICE + 1),
            PoolSwapTest.TestSettings(false, false),
            abi.encode(maker, s, P250, true)
        );
        assertEq(_claims(u, maker) - had, 1_000e6 - _fee(1_000e6));
        Order memory o = Order(maker, s, u, false, 6 ether, P250, true, 1);
        vm.prank(maker);
        swap.cancel(o, true);
        assertEq(_claims(s, maker), 1e32 + 6 ether);
        assertEq(usdc.balanceOf(maker), tokens);
    }

    /// @dev Deposit tokens, trade in claims, leave in tokens.
    function test_redeem() public {
        uint256 eth = maker.balance;
        vm.startPrank(maker);
        swap.redeem(s, 3 ether);
        assertEq(maker.balance - eth, 3 ether);
        assertEq(_claims(s, maker), 1e32 - 3 ether);
        uint256 had = usdc.balanceOf(maker);
        swap.redeem(u, 7);
        assertEq(usdc.balanceOf(maker) - had, 7);
        swap.redeem(u, 0);
        vm.expectRevert(stdError.arithmeticError);
        swap.redeem(u, 1e32);
    }

    function test_gasInClaims() public {
        for (uint256 i; i < 2; ++i) {
            Claims c = i == 0 ? Claims.None : Claims.Both;
            uint256 price = P250 - i * 1e18;
            vm.prank(maker);
            (Order memory o,,) = swap.place{value: _value(false, 1 ether, c)}(s, u, false, 1 ether, price, c);
            vm.cool(address(swap));
            vm.cool(address(pm));
            vm.cool(address(usdc));
            vm.prank(taker);
            uint256 before = gasleft();
            swap.fill(s, u, true, 300e6, price, c, "");
            emit log_named_uint(i == 0 ? "fill in tokens" : "fill in claims", before - gasleft());
            vm.cool(address(swap));
            vm.cool(address(pm));
            vm.cool(address(usdc));
            before = gasleft();
            swap.claim(o);
            emit log_named_uint(i == 0 ? "claim in tokens" : "claim in claims", before - gasleft());
        }
    }
}

/// @dev Pays for a fill with claims it mints in the callback.
contract ClaimsFiller is IFiller {
    AsyncSwap immutable SWAP;
    IPoolManager immutable PM;

    constructor(AsyncSwap s) payable {
        (SWAP, PM) = (s, s.poolManager());
    }

    function run(Currency base, Currency quote, bool isBuy, uint256 amount, uint256 limit, bool pays) external {
        if (pays) PM.setOperator(address(SWAP), true);
        SWAP.fill(base, quote, isBuy, amount, limit, Claims.Both, "x");
    }

    function onFill(Currency input, Currency, uint256 owed, uint256, bytes calldata) external {
        if (PM.isOperator(address(this), address(SWAP))) {
            PM.settleFor{value: address(this).balance}(address(this));
            PM.mint(address(this), input.toId(), owed);
        }
    }
}

/// @dev The problems the 2026-12 review found, each as it was shown.
contract ReviewTest is Base {
    function setUp() public {
        least = 1e6;
        _deploy();
    }

    /// @dev USDC blocks the maker. They can still leave with everything, and be paid when they are unblocked.
    function test_blockedMakerCanCancel() public {
        Order memory o = _place(maker, false, 100e18, P250);
        vm.prank(taker);
        swap.fill(s, u, true, 250e6, P250, Claims.None, "");
        vm.mockCallRevert(address(usdc), abi.encodeWithSelector(usdc.transfer.selector, maker), "blocked");
        vm.startPrank(maker);
        vm.expectRevert();
        swap.cancel(o, false);
        swap.cancel(o, true);
        assertEq(_claims(s, maker), 99e18);
        assertEq(_claims(u, maker), 250e6 - _fee(250e6));
        assertEq(swap.depth(s, u, false, P250), 0);
        pm.setOperator(address(swap), true);
        swap.redeem(s, 99e18);
        vm.clearMockedCalls();
        swap.redeem(u, 250e6 - _fee(250e6));
    }

    function testFuzz_coveredSellLeavesNothing(uint256 amount, uint256 price) public {
        price = bound(price, 100_000, 999_999) * 1e15; // $100 to $1,000
        _place(maker, true, 10_000_000e6, 999_999e15);
        amount = bound(amount, 1e16, 10e18);
        uint256 had = stock.balanceOf(taker);
        vm.prank(taker);
        (Order memory o,, uint256 returned) = swap.place(s, u, false, amount, price, Claims.None);
        assertEq(o.amount, 0);
        assertLe(returned, 1e10);
        assertEq(had - stock.balanceOf(taker), amount - returned);
        (uint256 ask,) = swap.best(s, u, false);
        assertEq(ask, 0);
    }

    function test_smallOrdersCannotWait() public {
        vm.startPrank(maker);
        vm.expectRevert(AsyncSwap.OrderTooSmall.selector);
        swap.place(s, u, true, 1e6 - 1, P250, Claims.None);
        swap.place(s, u, true, 1e6, P250, Claims.None);
        vm.expectRevert(AsyncSwap.OrderTooSmall.selector);
        swap.place(s, u, false, 1e36 / uint256(251e18), 251e18, Claims.None); // $0.999999
        swap.place(s, u, false, 0.004e18, 251e18, Claims.None);
        // It can still trade, and what is left under $1 comes back.
        (Order memory o,, uint256 returned) = swap.place(s, u, true, 1.5e6, 251e18, Claims.None);
        assertEq(o.amount, 0);
        assertEq(returned, 0.496e6);
        assertEq(swap.minimum(u), 1e6);
        vm.stopPrank();
    }

    /// @dev A thousand prices in the way: a trade goes as far as it can, returns the rest, and can continue.
    function test_manyPricesCannotBlockATrade() public {
        for (uint256 i; i < 1000; ++i) {
            _place(maker, false, 0.01e18, 100e18 + i * 0.1e18);
        }
        Order memory behind = _place(maker, false, 10e18, P250);
        uint256 had = usdc.balanceOf(taker);
        uint256 most;
        vm.startPrank(taker);
        for (uint256 i; i < 4; ++i) {
            vm.cool(address(swap));
            uint256 before = gasleft();
            (Order memory o, uint256 received, uint256 returned) = swap.place(s, u, true, 5_000e6, P250, Claims.None);
            most = before - gasleft() > most ? before - gasleft() : most;
            assertEq(received > 0, true);
            if (i < 3) {
                assertEq(received, 2.56e18 - _fee(2.56e18), "256 prices");
                assertEq(o.amount, 0, "never left crossing the book");
                assertGt(returned, 0);
            } else {
                assertEq(_left(behind), 0);
                assertGt(o.amount, 0, "past them all, the rest waits");
            }
        }
        emit log_named_uint("most gas for 256 prices", most);
        assertLt(most, 10_000_000);
        assertLt(had - usdc.balanceOf(taker), 20_000e6);
    }

    /// @dev The same, with every price as far apart as it can be: each touches storage nothing else does.
    function test_mostGasForOneTrade() public {
        uint256 n;
        for (uint256 e = 14; e < 29 && n < 257; ++e) {
            for (uint256 i; i < 18 && n < 257; ++i) {
                _place(maker, false, 1e30 / 10 ** e + 1e18, (100_000 + i * 50_000) * 10 ** e);
                ++n;
            }
        }
        assertEq(n, 257);
        vm.cool(address(swap));
        vm.cool(address(pm));
        vm.prank(taker);
        uint256 before = gasleft();
        swap.fill(s, u, true, type(uint256).max, type(uint256).max, Claims.None, "");
        uint256 used = before - gasleft();
        emit log_named_uint("gas for 256 distant prices", used);
        assertLt(used, 15_000_000);
        (uint256 ask,) = swap.best(s, u, false);
        assertGt(ask, 0, "stopped at 256");
    }

    function test_exactly256PricesIsNotStopped() public {
        for (uint256 i; i < 256; ++i) {
            _place(maker, false, 0.01e18, 100e18 + i * 0.1e18);
        }
        Order memory o = _place(taker, true, 5_000e6, P250);
        assertGt(o.amount, 0);
        assertEq(swap.depth(s, u, true, P250), o.amount);
    }

    function test_hookReturnsWhatCannotWait() public {
        _place(maker, true, 2_500e6, P250);
        (Currency a, Currency b) = s < u ? (s, u) : (u, s);
        PoolKey memory key = PoolKey(a, b, 500, 10, IHooks(address(swap)));
        pm.initialize(key, 1 << 96);
        PoolSwapTest router = new PoolSwapTest(pm);
        vm.prank(taker);
        stock.approve(address(router), type(uint256).max);
        bool zero = a == s;
        uint256 had = stock.balanceOf(taker);
        vm.prank(taker);
        router.swap(
            key,
            SwapParams(zero, -10.001e18, zero ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1),
            PoolSwapTest.TestSettings(false, false),
            abi.encode(taker, s, P250, false)
        );
        assertEq(had - stock.balanceOf(taker), 10.001e18);
        assertEq(_claims(s, taker), 0.001e18, "the odd 0.001 came back");
        assertEq(swap.depth(s, u, false, P250), 0);
    }
}

contract ReviewEthTest is Base {
    function setUp() public {
        _deploy(true);
    }

    /// @dev A contract that can't take ETH buys some. Its USDC is not locked in.
    function test_cancelWithoutBeingAbleToReceiveEth() public {
        address c = address(new NoReceive());
        usdc.mint(c, 1_000e6);
        vm.startPrank(c);
        usdc.approve(address(swap), type(uint256).max);
        (Order memory o,,) = swap.place(s, u, true, 1_000e6, P250, Claims.None);
        vm.stopPrank();
        _place(taker, false, 1 ether, P250);
        vm.startPrank(c);
        vm.expectRevert();
        swap.cancel(o, false);
        swap.cancel(o, true);
        assertEq(_claims(u, c), 750e6);
        assertEq(_claims(s, c), 1 ether - _fee(1 ether));
    }

    function test_returnedEth() public {
        _place(maker, true, 250e6, P250);
        uint256 had = taker.balance;
        vm.prank(taker);
        (Order memory o,, uint256 returned) =
            swap.place{value: 1 ether + 7}(s, u, false, 1 ether + 7, P250, Claims.None);
        assertEq(o.amount, 0);
        assertEq(returned, 7);
        assertEq(had - taker.balance, 1 ether);
    }
}
