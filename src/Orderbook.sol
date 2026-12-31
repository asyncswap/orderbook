// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager, ModifyLiquidityParams, SwapParams} from "v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {BitMath} from "v4-core/libraries/BitMath.sol";
import {FixedPoint96} from "v4-core/libraries/FixedPoint96.sol";
import {FixedPoint128} from "v4-core/libraries/FixedPoint128.sol";
import {FullMath} from "v4-core/libraries/FullMath.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {SafeCast} from "v4-core/libraries/SafeCast.sol";
import {SqrtPriceMath} from "v4-core/libraries/SqrtPriceMath.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {BalanceDelta} from "v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "v4-core/types/BeforeSwapDelta.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolId} from "v4-core/types/PoolId.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";

/// @title Orderbook
/// @notice PROTOTYPE. Limit orders that wait as Uniswap v4 liquidity and earn LP fees. An order is liquidity in one tick
///         range the price has not reached. When a swap takes the price all the way through, this hook removes the
///         liquidity in that same swap, so the price coming back can't undo the fill.
///
/// @dev The hook owns the liquidity. Each range has its own tick orderbook on each side: one position that its orders share,
///      splitting the proceeds and fees by liquidity. A swap therefore pays per range it crosses, not per order.
///
///      Whether a tick orderbook is crossed depends only on the current tick, so there is no last tick to keep: the hook looks at
///      the nearest tick orderbook on each side until one is not crossed.
contract Orderbook is IUnlockCallback {
    using SafeCast for uint256;
    using SafeERC20 for IERC20;
    using StateLibrary for IPoolManager;

    /// @notice The most ranges a swap clears before it trades, and again after. If more are left before it, a swap back
    ///         towards them reverts with `ClearFirst` until they are cleared, so the price can't go back through an order it
    ///         already crossed. A swap further away goes ahead.
    uint256 public constant MAX_RANGES = 8;
    /// @notice The most ranges left by swaps that `place`, `cancel` and `claim` each clear.
    uint256 public constant ORDER_RANGES = 2;
    /// @notice What `feeRecipient` gets of what an order sold for, out of 10,000: 0.02%, rounded up. An order cancelled part of
    ///         the way pays it on that part. LP fees are all the owner's.
    uint256 public constant FEE_BPS = 2;
    /// @notice The most of either currency one tick orderbook can hold, about 5e33 units.
    uint256 public constant MAX_RANGE_AMOUNT = type(uint112).max;

    /// @dev The tick orderbook at one range, on one side.
    struct TickOrderbook {
        PoolKey key;
        int24 tick; // the lower end of the range, which is one tick spacing wide
        bool zeroForOne; // sells currency0 as the price rises, or currency1 as it falls
        bool filled;
        uint128 liquidity; // stays as it was at the fill, so shares don't depend on who claims first
        uint128 proceeds; // of the output currency, once filled
        uint256 feeGrowth0; // fees per unit of liquidity, times 2^128. Wraps, as in Uniswap
        uint256 feeGrowth1;
    }

    struct Position {
        uint128 liquidity;
        uint256 feeGrowth0; // what the tick orderbook's was when `owed0` was last brought up to date
        uint256 feeGrowth1;
        uint256 owed0;
        uint256 owed1;
    }

    enum Action {
        Place,
        SwapAndPlace,
        Close,
        Clear,
        Collect
    }

    IPoolManager public immutable poolManager;
    /// @notice Every pool trades this token, so one minimum in it covers them all.
    Currency public immutable usdc;
    /// @notice The least USDC an order can pay or ask for. It makes filling many ranges with tiny orders, to make swaps
    ///         cost more, tie up real money.
    uint256 public immutable minimum;
    address public immutable feeRecipient;

    /// @notice Fees waiting for `collect`.
    mapping(Currency => uint256) public fees;
    uint256 public lastOrderbook;
    mapping(uint256 orderbook => TickOrderbook) private _orderbooks;
    mapping(uint256 orderbook => mapping(address owner => Position)) private _positions;
    /// @dev The open tick orderbook at a range.
    mapping(PoolId => mapping(bool zeroForOne => mapping(int24 tick => uint256 orderbook))) public openOrderbook;
    /// @dev Ranges with an open tick orderbook, as a 256-ary tree of bitmaps. A lower slot is reached sooner.
    mapping(PoolId => mapping(bool zeroForOne => mapping(uint256 word => uint256))) private _ranges;

    event OrderPlaced(uint256 indexed orderbook, address indexed owner, uint128 liquidity, uint256 paid);
    /// @notice `owner` traded at once, before resting anything. What it paid includes the pool's fee.
    event OrderSwapped(
        PoolId indexed pool, address indexed owner, int24 tick, bool zeroForOne, uint256 paid, uint256 received
    );
    event OrderbookOpened(uint256 indexed orderbook, PoolId indexed pool, int24 tick, bool zeroForOne);
    event OrderbookFilled(uint256 indexed orderbook, uint256 proceeds);
    /// @notice An order was paid out, filled or not. Amounts include LP fees, and are after the 0.02%.
    event OrderClosed(uint256 indexed orderbook, address indexed owner, uint256 amount0, uint256 amount1);
    event FeesCollected(Currency indexed currency, uint256 amount);

    error WrongPool();
    error NotUsdcPool();
    error WrongFeeTier();
    error DonationsRefused();
    error MisalignedTick();
    error PriceAlreadyThere();
    error OrderTooSmall();
    error WrongValue();
    error WrongAmountArrived();
    error RefundFailed();
    error NoOrder();
    error NotFilled();
    error NotPoolManager();
    error ZeroAddress();
    error ClearFirst();
    error RangeTooLarge();

    modifier onlyPoolManager() {
        if (msg.sender != address(poolManager)) revert NotPoolManager();
        _;
    }

    constructor(IPoolManager _poolManager, Currency _usdc, uint256 _minimum, address _feeRecipient) {
        if (_feeRecipient == address(0)) revert ZeroAddress();
        (poolManager, usdc, minimum, feeRecipient) = (_poolManager, _usdc, _minimum, _feeRecipient);
        Hooks.Permissions memory permissions;
        permissions.beforeInitialize = true;
        permissions.beforeSwap = true;
        permissions.afterSwap = true;
        permissions.beforeDonate = true;
        Hooks.validateHookPermissions(IHooks(address(this)), permissions);
    }

    // ------------------------------------------------------------------ makers

    /// @notice Sell up to `amount` as the price crosses from `tick` to one tick spacing above it (currency0), or from
    ///         there down to `tick` (currency1). The price must not have entered the range yet. The average price is the
    ///         geometric mean of the two ends, and the LP fees come on top.
    ///         Your whole order at the range, with what was there before, must be worth at least `minimum` USDC.
    /// @return orderbook Identifies the order, with its owner. Placing again at the same range adds to it.
    /// @return paid What was taken: `amount`, less a little rounding.
    function place(PoolKey calldata key, int24 tick, bool zeroForOne, uint256 amount)
        external
        payable
        returns (uint256 orderbook, uint256 paid)
    {
        (orderbook, paid,) = _open(Action.Place, key, tick, zeroForOne, amount);
    }

    /// @notice Like `place`, but if the price has already reached the range, first swap in the pool until it is just past
    ///         the far side, then rest what is left there. That needs only the currency you sell.
    ///         The pool's price is never worse than the end of the range it stops at, but the swap pays the pool's fee,
    ///         which can take what you get slightly below it.
    ///         What is left isn't taken if it is too small to rest.
    /// @return orderbook Identifies the order that rests, or 0 if none does.
    /// @return paid What was taken, for both the swap and the order.
    /// @return received What the swap bought. It is sent to you at once.
    function swapAndPlace(PoolKey calldata key, int24 tick, bool zeroForOne, uint256 amount)
        external
        payable
        returns (uint256 orderbook, uint256 paid, uint256 received)
    {
        return _open(Action.SwapAndPlace, key, tick, zeroForOne, amount);
    }

    /// @notice Take your order out, whatever its state: its proceeds if it filled. Otherwise what it holds now, which
    ///         is some of each currency if the price is inside the range. The 0.02% fee is taken from what it sold for, and LP
    ///         fees are included.
    /// @param asClaims Receive PoolManager claims instead of tokens. They reach you even if a token refuses to pay you.
    function cancel(uint256 orderbook, bool asClaims) external returns (uint256 amount0, uint256 amount1) {
        return _close(orderbook, msg.sender, asClaims);
    }

    /// @notice Pay the owner of a filled order, less the 0.02% fee. Anyone can call it.
    function claim(uint256 orderbook, address owner) external returns (uint256 amount0, uint256 amount1) {
        if (!_orderbooks[orderbook].filled) revert NotFilled();
        return _close(orderbook, owner, false);
    }

    /// @notice Finish clearing ranges the price has crossed, if a swap crossed more than `MAX_RANGES`. Anyone can call it.
    function clear(PoolKey calldata key, uint256 maxRanges) external returns (uint256 cleared) {
        if (address(key.hooks) != address(this)) revert WrongPool();
        return abi.decode(poolManager.unlock(abi.encode(Action.Clear, abi.encode(key, maxRanges))), (uint256));
    }

    /// @notice Send a currency's fees to `feeRecipient`. Anyone can call it.
    function collect(Currency currency) external returns (uint256 amount) {
        amount = fees[currency];
        delete fees[currency];
        poolManager.unlock(abi.encode(Action.Collect, abi.encode(currency, amount)));
        emit FeesCollected(currency, amount);
    }

    // -------------------------------------------------------------------- hook

    /// @dev Pools without USDC, or with another fee than 0.05%, 0.3% or 1%, can't be created, so no order can be in one.
    ///      Uniswap can't pay out more than `type(int128).max` in fees at once. With a fee near 100%, someone who mints a
    ///      token freely could push a range past that, and its orders could then never be taken out.
    function beforeInitialize(address, PoolKey calldata key, uint160) external view onlyPoolManager returns (bytes4) {
        if (!(key.currency0 == usdc || key.currency1 == usdc)) revert NotUsdcPool();
        if (key.fee != 500 && key.fee != 3000 && key.fee != 10_000) revert WrongFeeTier();
        return IHooks.beforeInitialize.selector;
    }

    /// @dev A donation is a fee of any size, so it could freeze a range in the same way.
    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        revert DonationsRefused();
    }

    function beforeSwap(address, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        _clearBeforeSwap(key, params.zeroForOne);
        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
    }

    /// @dev Crossed ranges are filled before the price can move back through them. The swap's own side — the only one it
    ///      could undo — is cleared first and gets the whole budget, so crossed ranges on the far side can't starve it. If
    ///      its own side still has a crossed range after that, `clear` must run first. Whatever budget is left then clears
    ///      the far side, as before. Only a swap towards crossed ranges waits: selling currency0 lowers the price, so it can
    ///      only undo sales of currency0, and selling currency1 only those of currency1.
    function _clearBeforeSwap(PoolKey memory key, bool zeroForOne) private {
        uint256 cleared = _clearSide(key, zeroForOne, MAX_RANGES);
        if (cleared == MAX_RANGES && _isLeft(key, zeroForOne)) revert ClearFirst();
        _clearSide(key, !zeroForOne, MAX_RANGES - cleared);
    }

    /// @dev Whether one side has a crossed range that isn't cleared yet.
    function _isLeft(PoolKey memory key, bool zeroForOne) private view returns (bool) {
        PoolId pool = key.toId();
        (, int24 current,,) = poolManager.getSlot0(pool);
        (bool found, int24 tick) = nearest(pool, zeroForOne, key.tickSpacing);
        return found && _crossed(current, tick, key.tickSpacing, zeroForOne);
    }

    /// @dev Clears a few ranges after an order is placed or paid out. It is a call of its own, and allowed to fail, so that
    ///      no range can keep the owners of others from leaving.
    function _clearSome(PoolKey memory key) private {
        if (_isLeft(key, true) || _isLeft(key, false)) {
            try this.clear(key, ORDER_RANGES) {} catch {}
        }
    }

    /// @dev Whether the price has gone all the way through the range, so that an order there has sold.
    function _crossed(int24 current, int24 tick, int24 tickSpacing, bool zeroForOne) private pure returns (bool) {
        return zeroForOne ? current >= tick + tickSpacing : current < tick;
    }

    function afterSwap(address, PoolKey calldata key, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        onlyPoolManager
        returns (bytes4, int128)
    {
        _clear(key, MAX_RANGES);
        return (IHooks.afterSwap.selector, 0);
    }

    // ------------------------------------------------------------------- views

    function getOrderbook(uint256 orderbook) external view returns (TickOrderbook memory) {
        return _orderbooks[orderbook];
    }

    function liquidityOf(uint256 orderbook, address owner) external view returns (uint128) {
        return _positions[orderbook][owner].liquidity;
    }

    /// @notice The open tick orderbook the price would reach first on one side.
    function nearest(PoolId pool, bool zeroForOne, int24 tickSpacing) public view returns (bool found, int24 tick) {
        mapping(uint256 => uint256) storage ranges = _ranges[pool][zeroForOne];
        uint256 path;
        for (uint256 depth = 3; depth != 0; --depth) {
            uint256 word = ranges[depth << 24 | path];
            if (word == 0) return (false, 0); // only the root can be empty
            path = path << 8 | BitMath.leastSignificantBit(word);
        }
        if (!zeroForOne) path ^= 0xffffff;
        return (true, (int24(uint24(path)) ^ type(int24).min) * tickSpacing);
    }

    // --------------------------------------------------------------- internals

    function unlockCallback(bytes calldata data) external onlyPoolManager returns (bytes memory) {
        (Action action, bytes memory args) = abi.decode(data, (Action, bytes));
        if (action == Action.Place || action == Action.SwapAndPlace) {
            (PoolKey memory key, int24 tick, bool zeroForOne, uint256 amount, address owner) =
                abi.decode(args, (PoolKey, int24, bool, uint256, address));
            uint256 orderbook;
            uint256 paid;
            uint256 received;
            if (action == Action.SwapAndPlace) (paid, received) = _swap(key, tick, zeroForOne, amount, owner);
            // After a swap, what can't rest is left with its owner. Without one, resting is all there is to do.
            if (paid == 0 || _canRest(key, tick, zeroForOne, amount - paid, owner)) {
                uint256 rested;
                (orderbook, rested) = _rest(key, tick, zeroForOne, amount - paid, owner);
                paid += rested;
            }
            if (orderbook == 0 && received == 0) revert OrderTooSmall(); // it would have paid for nothing
            // Everything is recorded by now, so other code can run.
            _collect(zeroForOne ? key.currency0 : key.currency1, owner, paid);
            if (received != 0) poolManager.take(zeroForOne ? key.currency1 : key.currency0, owner, received);
            return abi.encode(orderbook, paid, received);
        }
        if (action == Action.Clear) {
            (PoolKey memory key, uint256 maxRanges) = abi.decode(args, (PoolKey, uint256));
            return abi.encode(_clear(key, maxRanges));
        }
        if (action == Action.Collect) {
            (Currency currency, uint256 amount) = abi.decode(args, (Currency, uint256));
            _pay(feeRecipient, currency, amount, false);
            return "";
        }
        (uint256 id, address to, bool asClaims) = abi.decode(args, (uint256, address, bool));
        (uint256 amount0, uint256 amount1) = _takeOut(id, to);
        PoolKey memory k = _orderbooks[id].key;
        _pay(to, k.currency0, amount0, asClaims);
        _pay(to, k.currency1, amount1, asClaims);
        return abi.encode(amount0, amount1);
    }

    function _open(Action action, PoolKey calldata key, int24 tick, bool zeroForOne, uint256 amount)
        private
        returns (uint256 orderbook, uint256 paid, uint256 received)
    {
        if (address(key.hooks) != address(this)) revert WrongPool();
        if (tick % key.tickSpacing != 0) revert MisalignedTick();
        bool isEth = zeroForOne && key.currency0.isAddressZero();
        if (msg.value != (isEth ? amount : 0)) revert WrongValue();
        bytes memory result =
            poolManager.unlock(abi.encode(action, abi.encode(key, tick, zeroForOne, amount, msg.sender)));
        (orderbook, paid, received) = abi.decode(result, (uint256, uint256, uint256));
        if (received == 0) _clearSome(key); // a swap has cleared already
        if (msg.value > paid) {
            (bool ok,) = msg.sender.call{value: msg.value - paid}("");
            if (!ok) revert RefundFailed();
        }
    }

    /// @dev Swaps only if the price has reached the range, and stops one step past its far side: at the end itself, the
    ///      pool's tick can still count as inside. Anything left over is then in a range that needs only the input.
    function _swap(PoolKey memory key, int24 tick, bool zeroForOne, uint256 amount, address owner)
        private
        returns (uint256 paid, uint256 received)
    {
        PoolId pool = key.toId();
        (, int24 current,,) = poolManager.getSlot0(pool);
        if (!_reached(current, tick, key.tickSpacing, zeroForOne)) return (0, 0);
        uint160 limit = zeroForOne
            ? TickMath.getSqrtPriceAtTick(tick) - 1
            : TickMath.getSqrtPriceAtTick(tick + key.tickSpacing) + 1;
        _clearBeforeSwap(key, zeroForOne);
        BalanceDelta delta = poolManager.swap(key, SwapParams(zeroForOne, -amount.toInt256(), limit), "");
        (int128 input, int128 output) =
            zeroForOne ? (delta.amount0(), delta.amount1()) : (delta.amount1(), delta.amount0());
        (paid, received) = (uint128(-input), uint128(output));
        emit OrderSwapped(pool, owner, tick, zeroForOne, paid, received);
        // The PoolManager doesn't call a hook about its own swaps, so the orders this one filled are cleared here.
        _clear(key, MAX_RANGES);
    }

    /// @dev Whether the price is inside the range or past it, so that an order there would trade at once.
    function _reached(int24 current, int24 tick, int24 tickSpacing, bool zeroForOne) private pure returns (bool) {
        return zeroForOne ? current >= tick : current < tick + tickSpacing;
    }

    /// @dev Whether `amount` more would make a large enough order.
    function _canRest(PoolKey memory key, int24 tick, bool zeroForOne, uint256 amount, address owner)
        private
        view
        returns (bool)
    {
        uint128 liquidity = _liquidityFor(tick, tick + key.tickSpacing, zeroForOne, amount);
        uint128 already = _positions[openOrderbook[key.toId()][zeroForOne][tick]][owner].liquidity;
        return liquidity != 0 && _isLargeEnough(key, tick, zeroForOne, already + liquidity);
    }

    /// @dev Adds an order to the pool. The caller must collect what it returns as paid.
    function _rest(PoolKey memory key, int24 tick, bool zeroForOne, uint256 amount, address owner)
        private
        returns (uint256 id, uint256 paid)
    {
        PoolId pool = key.toId();
        (, int24 current,,) = poolManager.getSlot0(pool);
        if (_reached(current, tick, key.tickSpacing, zeroForOne)) revert PriceAlreadyThere();
        uint128 liquidity = _liquidityFor(tick, tick + key.tickSpacing, zeroForOne, amount);
        if (liquidity == 0) revert OrderTooSmall();

        id = openOrderbook[pool][zeroForOne][tick];
        if (id == 0) {
            id = ++lastOrderbook;
            openOrderbook[pool][zeroForOne][tick] = id;
            (_orderbooks[id].key, _orderbooks[id].tick, _orderbooks[id].zeroForOne) = (key, tick, zeroForOne);
            _mark(pool, zeroForOne, tick / key.tickSpacing);
            emit OrderbookOpened(id, pool, tick, zeroForOne);
        }
        TickOrderbook storage orderbook = _orderbooks[id];
        // Fees so far belong to those already in the tick orderbook.
        BalanceDelta principal = _modify(orderbook, int256(uint256(liquidity)));
        Position storage position = _positions[id][owner];
        _accrue(orderbook, position);
        orderbook.liquidity += liquidity;
        position.liquidity += liquidity;
        _requirePayable(orderbook);
        if (!_isLargeEnough(key, tick, zeroForOne, position.liquidity)) revert OrderTooSmall();

        paid = uint256(-int256(zeroForOne ? principal.amount0() : principal.amount1()));
        emit OrderPlaced(id, owner, liquidity, paid);
    }

    /// @dev The PoolManager can't pay more than `type(int128).max` at once, of a range or of its unpaid fees. At 1% a swap, fees
    ///      need millions of swaps to get there from this.
    function _requirePayable(TickOrderbook storage orderbook) private view {
        uint160 a = TickMath.getSqrtPriceAtTick(orderbook.tick);
        uint160 b = TickMath.getSqrtPriceAtTick(orderbook.tick + orderbook.key.tickSpacing);
        if (
            SqrtPriceMath.getAmount0Delta(a, b, orderbook.liquidity, true) > MAX_RANGE_AMOUNT
                || SqrtPriceMath.getAmount1Delta(a, b, orderbook.liquidity, true) > MAX_RANGE_AMOUNT
        ) revert RangeTooLarge();
    }

    function _collect(Currency input, address owner, uint256 paid) private {
        poolManager.sync(input);
        if (input.isAddressZero()) {
            poolManager.settle{value: paid}();
        } else {
            IERC20(Currency.unwrap(input)).safeTransferFrom(owner, address(poolManager), paid);
            if (poolManager.settle() != paid) revert WrongAmountArrived();
        }
    }

    function _close(uint256 orderbook, address owner, bool asClaims)
        private
        returns (uint256 amount0, uint256 amount1)
    {
        if (_positions[orderbook][owner].liquidity == 0) revert NoOrder();
        bytes memory result = poolManager.unlock(abi.encode(Action.Close, abi.encode(orderbook, owner, asClaims)));
        (amount0, amount1) = abi.decode(result, (uint256, uint256));
        _clearSome(_orderbooks[orderbook].key);
    }

    /// @dev Removes `owner` from a tick orderbook. What they are due is then held here as claims.
    function _takeOut(uint256 id, address owner) private returns (uint256 amount0, uint256 amount1) {
        TickOrderbook storage orderbook = _orderbooks[id];
        Position storage position = _positions[id][owner];
        uint128 liquidity = position.liquidity;
        if (orderbook.filled) {
            uint256 share = FullMath.mulDiv(orderbook.proceeds, liquidity, orderbook.liquidity);
            (amount0, amount1) = orderbook.zeroForOne ? (uint256(0), share) : (share, uint256(0));
            _accrue(orderbook, position);
        } else {
            BalanceDelta principal = _modify(orderbook, -int256(uint256(liquidity)));
            (amount0, amount1) = (uint128(principal.amount0()), uint128(principal.amount1()));
            _mint(orderbook.key, amount0, amount1);
            _accrue(orderbook, position);
            orderbook.liquidity -= liquidity;
            if (orderbook.liquidity == 0) _closeRange(orderbook);
        }
        // What it sold pays the fee, whether or not all of it did.
        uint256 fee = FullMath.mulDivRoundingUp(orderbook.zeroForOne ? amount1 : amount0, FEE_BPS, 10_000);
        fees[orderbook.zeroForOne ? orderbook.key.currency1 : orderbook.key.currency0] += fee;
        if (orderbook.zeroForOne) amount1 -= fee;
        else amount0 -= fee;
        amount0 += position.owed0;
        amount1 += position.owed1;
        delete _positions[id][owner];
        emit OrderClosed(id, owner, amount0, amount1);
    }

    /// @dev Fills the tick orderbooks the price has gone all the way through, the currency0 side first. Removing them
    ///      doesn't move the price.
    function _clear(PoolKey memory key, uint256 maxRanges) private returns (uint256 cleared) {
        cleared = _clearSide(key, true, maxRanges);
        cleared += _clearSide(key, false, maxRanges - cleared);
    }

    /// @dev Fills the crossed tick orderbooks on one side, up to `maxRanges`.
    function _clearSide(PoolKey memory key, bool zeroForOne, uint256 maxRanges) private returns (uint256 cleared) {
        PoolId pool = key.toId();
        (, int24 current,,) = poolManager.getSlot0(pool);
        while (cleared < maxRanges) {
            (bool found, int24 tick) = nearest(pool, zeroForOne, key.tickSpacing);
            if (!found || !_crossed(current, tick, key.tickSpacing, zeroForOne)) break;
            _fill(openOrderbook[pool][zeroForOne][tick]);
            ++cleared;
        }
    }

    function _fill(uint256 id) private {
        TickOrderbook storage orderbook = _orderbooks[id];
        BalanceDelta principal = _modify(orderbook, -int256(uint256(orderbook.liquidity)));
        (uint256 amount0, uint256 amount1) = (uint128(principal.amount0()), uint128(principal.amount1()));
        _mint(orderbook.key, amount0, amount1);
        orderbook.proceeds = uint128(orderbook.zeroForOne ? amount1 : amount0); // there is none of the other
        orderbook.filled = true;
        _closeRange(orderbook);
        emit OrderbookFilled(id, orderbook.proceeds);
    }

    /// @dev Changes a tick orderbook's liquidity in the pool, and credits the fees it had earned to those in it. Returns the rest of
    ///      what the pool owes or is owed, which the caller must settle.
    function _modify(TickOrderbook storage orderbook, int256 change) private returns (BalanceDelta principal) {
        PoolKey memory key = orderbook.key;
        // The two sides can both have a tick orderbook at a range, so each has its own position.
        bytes32 salt = bytes32(uint256(orderbook.zeroForOne ? 1 : 0));
        (BalanceDelta delta, BalanceDelta fees) = poolManager.modifyLiquidity(
            key, ModifyLiquidityParams(orderbook.tick, orderbook.tick + key.tickSpacing, change, salt), ""
        );
        principal = delta - fees;
        (uint256 fee0, uint256 fee1) = (uint128(fees.amount0()), uint128(fees.amount1()));
        _mint(key, fee0, fee1);
        unchecked {
            if (fee0 != 0) orderbook.feeGrowth0 += FullMath.mulDiv(fee0, FixedPoint128.Q128, orderbook.liquidity);
            if (fee1 != 0) orderbook.feeGrowth1 += FullMath.mulDiv(fee1, FixedPoint128.Q128, orderbook.liquidity);
        }
    }

    function _accrue(TickOrderbook storage orderbook, Position storage position) private {
        (uint256 growth0, uint256 growth1) = (orderbook.feeGrowth0, orderbook.feeGrowth1);
        uint256 liquidity = position.liquidity;
        unchecked {
            position.owed0 += FullMath.mulDiv(growth0 - position.feeGrowth0, liquidity, FixedPoint128.Q128);
            position.owed1 += FullMath.mulDiv(growth1 - position.feeGrowth1, liquidity, FixedPoint128.Q128);
        }
        (position.feeGrowth0, position.feeGrowth1) = (growth0, growth1);
    }

    /// @dev Keeps what the pool owes as claims, so a swap that fills orders never moves their tokens or calls their owners.
    function _mint(PoolKey memory key, uint256 amount0, uint256 amount1) private {
        if (amount0 != 0) poolManager.mint(address(this), key.currency0.toId(), amount0);
        if (amount1 != 0) poolManager.mint(address(this), key.currency1.toId(), amount1);
    }

    function _pay(address to, Currency currency, uint256 amount, bool asClaims) private {
        if (amount == 0) return;
        if (asClaims) {
            poolManager.transfer(to, currency.toId(), amount);
        } else {
            poolManager.burn(address(this), currency.toId(), amount);
            poolManager.take(currency, to, amount);
        }
    }

    /// @dev The USDC the order pays or asks for, before fees, meets the minimum, and it asks for enough units that
    ///      rounding the fee up takes about 0.02% and not all of it.
    function _isLargeEnough(PoolKey memory key, int24 tick, bool zeroForOne, uint128 liquidity)
        private
        view
        returns (bool)
    {
        uint160 a = TickMath.getSqrtPriceAtTick(tick);
        uint160 b = TickMath.getSqrtPriceAtTick(tick + key.tickSpacing);
        // Rounded as the pool does: up for what it takes, down for what it gives.
        uint256 amount0 = SqrtPriceMath.getAmount0Delta(a, b, liquidity, zeroForOne);
        uint256 amount1 = SqrtPriceMath.getAmount1Delta(a, b, liquidity, !zeroForOne);
        return
            (zeroForOne ? amount1 : amount0) >= 10_000 / FEE_BPS
                && (key.currency0 == usdc ? amount0 : amount1) >= minimum;
    }

    /// @dev The most liquidity `amount` of one currency buys in a range that needs only that currency.
    function _liquidityFor(int24 lower, int24 upper, bool zeroForOne, uint256 amount) private pure returns (uint128) {
        uint256 a = TickMath.getSqrtPriceAtTick(lower);
        uint256 b = TickMath.getSqrtPriceAtTick(upper);
        uint256 perUnit = zeroForOne ? FullMath.mulDiv(a, b, FixedPoint96.Q96) : FixedPoint96.Q96;
        return FullMath.mulDiv(amount, perUnit, b - a).toUint128();
    }

    function _closeRange(TickOrderbook storage orderbook) private {
        PoolId pool = orderbook.key.toId();
        delete openOrderbook[pool][orderbook.zeroForOne][orderbook.tick];
        _unmark(pool, orderbook.zeroForOne, orderbook.tick / orderbook.key.tickSpacing);
    }

    /// @dev Ticks in order, flipped for the side the price reaches from above, so the nearest is the lowest.
    function _slot(bool zeroForOne, int24 compressed) private pure returns (uint256 slot) {
        slot = uint24(compressed ^ type(int24).min);
        if (!zeroForOne) slot ^= 0xffffff;
    }

    function _mark(PoolId pool, bool zeroForOne, int24 compressed) private {
        mapping(uint256 => uint256) storage ranges = _ranges[pool][zeroForOne];
        uint256 path = _slot(zeroForOne, compressed);
        for (uint256 depth = 1; depth <= 3; ++depth) {
            uint256 bit = 1 << (path & 0xff);
            path >>= 8;
            uint256 word = ranges[depth << 24 | path];
            ranges[depth << 24 | path] = word | bit;
            if (word != 0) return;
        }
    }

    function _unmark(PoolId pool, bool zeroForOne, int24 compressed) private {
        mapping(uint256 => uint256) storage ranges = _ranges[pool][zeroForOne];
        uint256 path = _slot(zeroForOne, compressed);
        for (uint256 depth = 1; depth <= 3; ++depth) {
            uint256 bit = 1 << (path & 0xff);
            path >>= 8;
            uint256 word = ranges[depth << 24 | path] & ~bit;
            ranges[depth << 24 | path] = word;
            if (word != 0) return;
        }
    }
}
