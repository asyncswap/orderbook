# How it works

The whole protocol is one Uniswap v4 hook, [`Orderbook.sol`](../src/Orderbook.sol).

## Orders are liquidity

A Uniswap position whose range is entirely above or below the price holds only one token. As the price moves through the range, the pool sells that token for the other. That is already most of a limit order.

What is missing is that it stays filled. An ordinary position turns back if the price returns. The hook fixes that:

```mermaid
flowchart LR
    S[A swap ends] --> Q{Has the price gone all the way<br/>through the nearest range?}
    Q -- yes --> R[Remove its liquidity<br/>and keep the proceeds]
    R --> Q
    Q -- no --> D[Done]
```

This runs inside the swap itself, so nobody can move the price back first. Removing the liquidity doesn't move the price.

## One position for many orders

Each range has its own tick orderbook on each side. Its orders share one position. The hook records each owner's share of its liquidity. A swap pays for each range it crosses, about 150,000 to 230,000 gas, however many orders are in it.

When a tick orderbook fills, it closes. The next order at that range opens a new one, so old and new orders never mix.

## Finding the next range

Whether a range has been crossed depends only on the current price. Open ranges are kept as a tree of bitmaps, so finding the nearest takes three storage reads, however many there are.

A swap clears up to 8 ranges after it trades. The next swap clears up to 8 of what is left before it trades, so the price can't go back through an order it already crossed. If that isn't enough, a swap back towards the rest reverts with `ClearFirst`. One further away can't undo them, so it goes ahead. Anyone can call `clear(key, maxRanges)`, in several calls if there are many.

`place`, `cancel` and `claim` also clear up to 2 each, once their own work is done. If that fails they carry on without it, so no range can stop the owners of others from leaving.

## Swapping from the hook

`swapAndPlace` makes the hook swap in its own pool. Uniswap doesn't call a hook about its own swaps, so it clears by itself, before and after. It stops one step past the end of the range, because exactly at the end the pool can still count the price as inside.

## Where the money is

| Order | Where its funds are |
| --- | --- |
| Waiting | In the pool, as liquidity the hook owns |
| Filled | In the PoolManager, as ERC-6909 claims the hook owns |
| Fees earned | The same claims, collected whenever the tick orderbook changes |

The contract holds no tokens itself, and keeps no ETH between transactions.

## The fee

An order pays 0.02% of what it sold for, rounded up, when it is claimed or cancelled. One cancelled part of the way pays on the part that sold, and one that sold nothing pays nothing. LP fees are all the owner's. What `swapAndPlace` trades at once doesn't pay it either.

Fees wait in the contract as claims, in the currency the order received. Anyone can call `collect(currency)`, and it always pays `feeRecipient`, the Async Swap Safe. The rate and the recipient are fixed at deployment.

## Rounding

Deposits round up and payouts round down, as in Uniswap. Each is within a few of the token's smallest units, and the difference stays in the contract.

## What it doesn't do

There is no admin, upgrade, pause or expiry.
