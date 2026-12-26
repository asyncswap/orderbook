# Audit scope

**Not started.** The [audits of v2](https://github.com/asyncswap/contracts/tree/main/audit) reviewed a different protocol, so none of them covers this one. The commit to review will be
frozen here before an audit begins.

## In scope

| File | Lines | What it does |
| --- | --- | --- |
| [`src/AsyncSwap.sol`](../src/AsyncSwap.sol) | 473 | Orders, matching, claims, fees, settlement and the Uniswap v4 hook |
| [`src/Book.sol`](../src/Book.sol) | 150 | Price slots, the queue at each price, the best-price bitmap, and the amount and fee math |
| [`src/IFiller.sol`](../src/IFiller.sol) | 13 | The flash-fill callback |

Solidity 0.8.26, optimizer on with 10,000 runs. It builds on Uniswap v4's `PoolManager` and OpenZeppelin's `SafeERC20`
and `Math`.

## What must always hold

1. **Solvent.** For every token, the contract's PoolManager claims cover every unsold deposit, every unclaimed proceed
   and every uncollected fee.
2. **Fair price.** A maker receives their price on what sold, less the fee and at most one unit. A taker never trades at
   a level worse than their limit.
3. **Fair order.** Better prices fill first, then earlier orders. Cancelling an order changes nobody else's share.
4. **Always able to leave.** An owner can cancel at any time, in claims if tokens or ETH can't reach them, and receive
   exactly what hasn't sold.
5. **Paid once.** Claiming in many parts pays the same as claiming once, and only ever the owner.
6. **Safe to re-enter.** No function writes storage after it calls another contract.
7. **No ETH left behind.** The contract's own ETH balance is zero after every transaction, apart from ETH forced into it.
8. **Claims are the caller's own.** Paying or redeeming in claims only ever spends the caller's balance, and an order always
   pays in the form its owner chose.
9. **Never crossed.** The best buy price is always below the best sell price. Nothing waits that is under a minimum or
   can't earn one unit.

## Worth a close look

- Rounding across `_match` and `_claim`, where payments round up and proceeds round down.
- `Book.push` and `Book.remove`: the Fenwick tree as the queue grows and orders leave it.
- `_run` inside someone else's unlock, where settlement is only checked when the outer unlock ends.
- `_place` returning what can't wait, especially from the hook, where it is minted as claims before the swapper pays.
- `_run` when only claims move: it settles with no unlock, so nothing checks for debts afterwards.
- A flash fill that owes ETH, which the filler settles on the contract's behalf.
- The `unchecked`-free arithmetic at the top of the 128-bit range.

## Accepted

- No admin, upgrade or pause, so a bug can't be patched in place.
- Tokens that charge a transfer fee are refused with `WrongAmountArrived`, and a token can't be traded against itself. Rebases are not tracked. Tokens with very few decimals round badly.
- (base, quote) and (quote, base) are separate books.
- Minimum-size orders at many prices, or orders filled down to dust, raise the gas of a trade that crosses them. A trade
  stops after 256 prices.
- `claim` pays in the form the order chose, so a blocked owner can't be paid that way. They can cancel into claims.
- The minimums are fixed at deployment, and tokens without one only need to earn one unit.
