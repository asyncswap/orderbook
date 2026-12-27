# Fill orders

Fillers trade with the orders waiting in the book. You can use your own money, or pay for a fill with the tokens it buys.

## Fill with your own money

Call `fill(base, quote, isBuy, amountIn, limit, claims, data)` with empty `data`.

- `isBuy` is **your** side: `true` buys from the sell orders.
- `amountIn` is the most you will pay. Only what trades is taken.
- `limit` is the worst price you accept.
- `claims` picks tokens or [PoolManager claims](trade.md#trade-in-claims), for paying and for being paid.

It starts at the best price and works down until your money or the orders within your limit run out. It returns what you paid and what you received after the 0.02% fee. If nothing is within your limit, it returns zeros instead of failing.

To pay in ETH, send exactly `amountIn`. What isn't used comes back in the same transaction.

`fill` leaves nothing in the book. To leave the rest waiting as an order, use [`place`](trade.md).

## All or nothing

Call `fillAll` with the same inputs. It trades all of `amountIn` within your limit, or reverts with `NotAllFilled` and you lose only gas.

- **A tiny remainder can be left.** If what is left is too little to buy one unit of the output, it counts as filled and isn't taken. `paid` says exactly how much was used.
- **`amountIn` is an exact amount here**, so sending the largest number to mean "as much as possible" reverts. Use `fill` for that.
- **It must fit in one transaction**, so a trade that needs more than 256 price levels reverts.
- **It works with flash fills.** Your callback runs only if everything trades.

## What it costs

A fill at one price uses about 150,000 gas, whether it fills one order or thousands. Each extra price level adds about 16,000 gas when prices are close together, and up to about 24,000 when they are far apart.

A trade crosses at most 256 price levels, about 6 million gas at worst, and then stops: `paid` says how much was used. Send it again to continue.

## Flash fill

Pass anything in `data`, and you get the tokens before you pay:

1. AsyncSwap sends you the output.
2. It calls `onFill` on your contract, where you raise the payment, for example by selling the output in a pool.
3. It collects what you owe. If you can't pay, everything reverts and you lose only gas.

```solidity
import {Currency} from "v4-core/types/Currency.sol";
import {IFiller} from "src/IFiller.sol";

contract MyFiller is IFiller {
    function onFill(Currency input, Currency output, uint256 owed, uint256 received, bytes calldata data) external {
        require(msg.sender == ASYNC_SWAP);
        // Sell `received` of `output` for at least `owed` of `input`.
        // AsyncSwap then pulls `owed` from this contract, so approve it first.
    }
}
```

Uniswap's PoolManager is already unlocked during the callback, so you can call `poolManager.swap` directly.

**If you owe ETH**, nothing can be pulled. Pay it in the callback:

```solidity
poolManager.settleFor{value: owed}(msg.sender);
```

**If you receive ETH**, your contract needs a `receive` function.

**With claims**, the output arrives and the payment is pulled as PoolManager claims, so no token or ETH has to move. Inside the callback you can burn and mint claims on the PoolManager to pay for a swap. This is the cheapest way to fill against a Uniswap pool, and it works the same for ETH.

The [tests](../test/AsyncSwap.t.sol) have a working filler, `PoolFiller`, that pays with a Uniswap pool's liquidity. `ClaimsFiller` pays in claims.

## Earn from the book

- **Arbitrage.** When an order's price is better than a pool's, flash fill it and sell into the pool. You keep the difference.
- **Crossed prices.** A new order trades with the book by itself, so there is no gap between a buy and a sell order to collect.
- **Market making.** Place orders on both sides and claim as they fill.
