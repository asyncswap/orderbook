# Audit scope

**Not started.** The [audits of v2](https://github.com/asyncswap/contracts/tree/main/audit) reviewed a different protocol, so none of them covers this one. The commit to review will be
frozen here before an audit begins.

## In scope

| File | Lines | What it does |
| --- | --- | --- |
| [`src/Orderbook.sol`](../src/Orderbook.sol) | 604 | Orders, the tick orderbook at each range, fees, payouts and the Uniswap v4 hook |

Solidity 0.8.26, optimizer on with 10,000 runs. It builds on Uniswap v4's `PoolManager` and libraries, and OpenZeppelin's
`SafeERC20`.

## What must always hold

1. **Solvent.** For every token, the contract's pool positions and PoolManager claims cover every waiting order, every
   unclaimed proceed and every fee owed.
2. **Filled is final.** Once the price has gone all the way through a range, no later price change alters what its owners
   receive, even if it isn't cleared yet.
3. **Fair shares.** Owners in a tick orderbook split proceeds and fees by liquidity. Joining, claiming or cancelling changes nobody
   else's share.
4. **Fair price.** `swapAndPlace` never trades past the end of the range, and never takes more than `amount`.
5. **Always able to leave.** An owner can cancel at any time, in claims if tokens or ETH can't reach them.
6. **Paid once**, and only ever the owner, apart from 0.02% of what the order sold for, rounded up, which only `feeRecipient`
   can receive.
7. **Safe to re-enter.** Everything is recorded before another contract is called.
8. **Swaps keep working.** No order or owner can make a swap in the pool revert, except with `ClearFirst` while more than
   `MAX_RANGES` crossed ranges are left, and then only a swap back towards them. Anyone can end that with `clear`.
9. **No ETH left behind.** The contract's own ETH balance is zero after every transaction, apart from ETH forced into it.

## Worth a close look

- `_modify` and `_accrue`: fees are credited before liquidity changes, and growth wraps on purpose.
- `_takeOut` from a filled tick orderbook, where `liquidity` stays as it was at the fill.
- `_swap`: the hook's own swap doesn't trigger `afterSwap`, so it clears by itself, before and after, and stops one step
  past the range.
- `_clearBeforeSwap` when more than `MAX_RANGES` were crossed. It checks only the side that the swap could undo.
- `_clearSome`, which `place`, `cancel` and `claim` run last. It calls `clear` from outside, so that a failure there can't
  stop them.
- `_slot` and the bitmaps at the ends of the tick range and for each tick spacing.
- `_isLargeEnough`, which rounds as the pool does.

## Accepted

- Fees owed to a range must fit in `int128`, or `modifyLiquidity` reverts and rules 5 and 8 break there. Donations are refused
  and pool fees limited to 0.05%, 0.3% and 1%, and a range holds at most `MAX_RANGE_AMOUNT` of either currency, so that
  reaching it takes millions of swaps. Orders at an absurdly low token price are refused with `RangeTooLarge`.
- No admin, upgrade or pause, so a bug can't be patched in place.
- A partial fill turns back if the price does.
- Orders at the minimum in many ranges raise the gas of swaps that cross them. A swap clears at most 8
  before it trades and 8 after. Past 16 crossed at once, swaps back towards them
  wait for `clear`.
- Tokens that charge a transfer fee are refused with `WrongAmountArrived`. Rebases are not tracked.
- `claim` pays only in tokens or ETH, so a blocked owner can't be paid that way. They can cancel into claims.
- The dollar token, minimum and fee recipient are fixed at deployment.
- Orders that ask for fewer than 5,000 of a token's smallest units are refused, whatever they are worth.
