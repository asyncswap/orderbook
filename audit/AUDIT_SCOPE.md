# Audit scope

**Not started.** The [audits of v2](https://github.com/asyncswap/contracts/tree/main/audit) reviewed a different protocol, so none of them covers this one. The commit to review will be
frozen here before an audit begins.

## In scope

| File | Lines | What it does |
| --- | --- | --- |
| [`src/Orderbook.sol`](../src/Orderbook.sol) | 533 | Orders, the tick orderbook at each range, fees, payouts and the Uniswap v4 hook |

Solidity 0.8.26, optimizer on with 10,000 runs. It builds on Uniswap v4's `PoolManager` and libraries, and OpenZeppelin's
`SafeERC20`.

## What must always hold

1. **Solvent.** For every token, the contract's pool positions and PoolManager claims cover every waiting order, every
   unclaimed proceed and every fee owed.
2. **Filled is final.** Once the price has gone all the way through a range and it is cleared, no later price change alters
   what its owners receive.
3. **Fair shares.** Owners in a tick orderbook split proceeds and fees by liquidity. Joining, claiming or cancelling changes nobody
   else's share.
4. **Fair price.** `swapAndPlace` never trades past the end of the range, and never takes more than `amount`.
5. **Always able to leave.** An owner can cancel at any time, in claims if tokens or ETH can't reach them.
6. **Paid once**, and only ever the owner, apart from 0.02% of a filled order's proceeds, rounded up, which only `feeRecipient`
   can receive.
7. **Safe to re-enter.** Everything is recorded before another contract is called.
8. **Swaps keep working.** No order or owner can make a swap in the pool revert.
9. **No ETH left behind.** The contract's own ETH balance is zero after every transaction, apart from ETH forced into it.

## Worth a close look

- `_modify` and `_accrue`: fees are credited before liquidity changes, and growth wraps on purpose.
- `_takeOut` from a filled tick orderbook, where `liquidity` stays as it was at the fill.
- `_swap`: the hook's own swap doesn't trigger `afterSwap`, so it clears by itself and stops one step past the range.
- `_clear` when more than `MAX_RANGES` were crossed, and the price returns before the rest are cleared.
- `_slot` and the bitmaps at the ends of the tick range and for each tick spacing.
- `_isLargeEnough`, which rounds as the pool does.

## Accepted

- Fees owed to a range must fit in `int128`, or `modifyLiquidity` reverts and rules 5 and 8 break there. Donations are refused
  and pool fees limited to 0.05%, 0.3% and 1%, so that reaching it takes an impractical number of swaps. At an absurdly low token price it
  could still happen, to orders placed at that price.
- No admin, upgrade or pause, so a bug can't be patched in place.
- A partial fill turns back if the price does.
- Orders at the minimum in many ranges raise the gas of swaps that cross them. A swap clears at most 8.
- Tokens that charge a transfer fee are refused with `WrongAmountArrived`. Rebases are not tracked.
- `claim` pays only in tokens or ETH, so a blocked owner can't be paid that way. They can cancel into claims.
- The dollar token, minimum and fee recipient are fixed at deployment.
- An order pays the 0.02% only once it is cleared. One that is cancelled first pays nothing, even if the price has gone
  through its range and the swap left it for later.
