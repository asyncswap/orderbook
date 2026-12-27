# How it works

Async Swap is one contract, [`AsyncSwap.sol`](../src/AsyncSwap.sol), with its queues and prices in [`Book.sol`](../src/Book.sol).

## The book

Each pair has two sides, buy orders and sell orders. Each side is a list of price levels, and each level is a queue of tokens.

```mermaid
flowchart LR
    N[New order] --> M{Does its price meet<br/>the best opposite level?}
    M -- yes --> F[Fill that level at its price]
    F --> M
    M -- no --> R[The rest joins the queue<br/>at its own price]
```

Finding the best price takes four storage reads, however many prices are in use. They are kept as a tree of bitmaps.

## Filling thousands of orders at once

Every order at a level has exactly the same price. That makes a level one long queue of tokens, where each order owns a stretch:

```
queue at $250   | Ana: 10 | Ben: 25 | Cy: 5 | Dee: 60 |
sold so far     ^^^^^^^^^^^^^^^^^^^^^ 35
```

A fill moves the "sold so far" mark and changes nothing else. Here one fill of 35 finished Ana's and Ben's orders, and the contract didn't touch either. When Ben claims, it compares his stretch with the mark.

Cancelling removes a stretch, and everyone behind moves up. A Fenwick tree keeps track of where each stretch starts, so claiming and cancelling stay cheap in a long queue: their cost grows with the number of digits in the queue's length, not with the length.

The idea of clearing a level without touching its orders comes from Warp (Poon and Jeffrey, SBC 2023).

## Where the money is

Deposits sit in Uniswap v4's PoolManager, and AsyncSwap holds them as ERC-6909 claims. The contract holds no tokens itself, and keeps no ETH between transactions.

| Action | What moves |
| --- | --- |
| `place` | Your deposit goes into the PoolManager. What trades at once comes out to you |
| `fill`, `fillAll` | The output goes to the filler, then their payment goes in |
| `claim` | The proceeds go to the order's owner |
| `cancel` | What is left, and any proceeds, go to the owner, as tokens or claims |
| `redeem` | Your claims become tokens or ETH |
| `collect` | Fees go to the fixed fee recipient |

Anyone can also [trade in claims](trade.md#trade-in-claims). Then only balances inside the PoolManager change: no token moves, and no other code runs.

If a token delivers less than it should, or a filler doesn't pay, the PoolManager sees the debt and the whole transaction reverts.

## Rounding

A filler's payment rounds up and a maker's proceeds round down, so the orders at a level are never owed more than was paid for them. Each rounding is under one unit of the token, for example 0.000001 USDC, and stays in the contract.

That is nothing for tokens with 6 or more decimals. Don't use the book for tokens with very few: one unit of a token with no decimals is a whole token.

## What it doesn't do

There is no admin, upgrade, pause, expiry or auction. Plain Uniswap swaps don't use the book, and pool liquidity doesn't fill orders unless a filler brings them together.
