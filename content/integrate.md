# Integrate

Everything goes through one contract, which is also the pool's hook. Its address on each network will be in [Deployments](deployments.md).

## The pool

```solidity
PoolKey(currency0, currency1, fee, tickSpacing, hook)
```

`currency0` is the token with the lower address, and ETH is the zero address. One of the two must be the contract's `usdc()`. Anyone can create a pool with `PoolManager.initialize`. Creating one without USDC reverts.

## Prices and ticks

Uniswap prices are `currency1` per `currency0`, in smallest units:

```
price = humanPrice × 10 ^ (decimals1 − decimals0)
tick  = floor(log(price) / log(1.0001))
```

ETH at $3,000 with 6-decimal USDC as `currency1` is `3000 × 10^-12`, tick −196257. Round the tick down to a multiple of the tick spacing to get the lower end of the range.

If USDC is `currency0`, the price is upside down: tokens per dollar. The tick falls when the token's dollar price rises, so selling the token (`currency1`) still fills as its price goes up.

## Read

| Call | Returns |
| --- | --- |
| `getOrderbook(orderbook)` | The pool, range and side, whether it filled, its liquidity and its proceeds |
| `liquidityOf(orderbook, owner)` | An owner's share of that liquidity |
| `openOrderbook(poolId, zeroForOne, tick)` | The tick orderbook waiting at a range, or 0 |
| `nearest(poolId, zeroForOne, tickSpacing)` | The range the price would reach first on one side |
| `usdc()`, `minimum()` | The dollar token, and the smallest order in it |
| `fees(currency)`, `feeRecipient()` | Fees waiting for `collect`, and who gets them |

To see what an owner would receive now, with LP fees and after the 0.02% fee, simulate `cancel` from their address with `eth_call`.

## Follow orders from events

| Event | Meaning |
| --- | --- |
| `OrderbookOpened(orderbook, pool, tick, zeroForOne)` | The first order at a range |
| `OrderPlaced(orderbook, owner, liquidity, paid)` | An order, or an addition to one |
| `OrderSwapped(pool, owner, tick, zeroForOne, paid, received)` | What `swapAndPlace` traded at once |
| `OrderbookFilled(orderbook, proceeds)` | Every order in the tick orderbook is filled |
| `OrderClosed(orderbook, owner, amount0, amount1)` | An owner was paid out and has left, by `claim` or `cancel`. The amounts are what they got |
| `FeesCollected(currency, amount)` | Fees were sent to the Safe |

There is no event per filled order. When a tick orderbook fills, each owner's part of `proceeds` is their liquidity divided by the tick orderbook's. They receive that less 0.02%, plus their LP fees.

## Swap in these pools

Any router that supports hooked v4 pools works. Swaps need no hook data and the hook takes nothing from swaps, so quotes need no adjustment. A swap that crosses ranges with orders costs more gas. Estimate it by simulating the swap. As a guide, set the gas limit 270,000 higher for each range, up to 8, and 60,000 for each one after that. Refunds return part of it.

A swap also clears up to 8 ranges an earlier one left, before it trades. If even more are left, and the swap would take the price back towards them, it reverts with `ClearFirst`, wrapped by the PoolManager. Swaps the other way go ahead. Call `clear(key, maxRanges)` and try again, or simulate the swap first and send both in one transaction if it needs it. A keeper that does this after large swaps keeps other routers working.

## Common mistakes

- Using a tick that isn't a multiple of the tick spacing, which reverts with `MisalignedTick`.
- Sending ETH that isn't exactly `amount`, or any with a token sale, which reverts with `WrongValue`.
- Treating a range the price is inside as filled. Only `filled` in `getOrderbook` is final.
- Waiting for proceeds without calling `claim`.
- Losing the tick orderbook number. Find it again in `OrderPlaced`, by owner.
