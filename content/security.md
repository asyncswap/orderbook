# Security

**This is an unaudited prototype and is not deployed.** Earlier audits and proofs covered a different protocol. See the [audit scope](../audit/AUDIT_SCOPE.md).

## What you trust

- **The Orderbook code.** It can't be upgraded or paused. A bug can't be patched, only replaced by a new deployment.
- **Uniswap v4's PoolManager**, which holds every deposit.
- **The tokens you trade.** An issuer that can freeze or block an address can do it here too. A blocked owner can still cancel into PoolManager claims and leave, and nobody else's order is affected.

Nobody else can cancel your order. Anyone can `claim` a filled one for you, and it pays only you. The 0.02% fee can only go to the address set at deployment, the Async Swap Safe.

## How reentrancy is handled

Tokens and ETH payouts can run other people's code. Two things keep that safe:

1. **The contract updates its own records before it calls anyone.** By the time other code runs, the order or payout is already recorded, so it can't happen twice.
2. **The PoolManager settles the bill.** If the contract owes or is owed anything when the transaction ends, everything reverts.

A swap that fills orders never moves their tokens or calls their owners. It keeps the proceeds as claims, so one owner can't make other people's swaps fail.

## Why donations and other pool fees are refused

Uniswap can't pay out more than about 1.7 × 10^38 of a token's smallest unit in fees at once. Someone who mints their own token freely could push a range past that, and its orders could then never be cancelled or filled. So these pools refuse Uniswap's `donate`, a pool's fee can only be 0.05%, 0.3% or 1%, and one range can't hold more than about 5 × 10^33 units of either token. Swaps alone would then take millions to get there. An order that would take a range past that reverts with `RangeTooLarge`.

## How it is tested

All of it is in [`test/Orderbook.t.sol`](../test/Orderbook.t.sol), and runs with a token and with ETH.

| Test | What it checks |
| --- | --- |
| Random sequences | After random orders, swaps and cancels, every order is backed and everyone can leave |
| Range ends | Fills happen exactly when the price passes the end of a range, and not one step before |
| Limit price | Random `swapAndPlace` calls never trade worse than the end of the range, less the pool's fee |
| Reentrancy | An owner who swaps through orders while being paid can't change what anyone gets |
| The 0.02% fee | It is taken once, on exactly what an order sold for, and only the Safe can receive it |
| Hostile tokens | Donations are refused, and 600 huge swaps at the highest fee don't come near the limit that would freeze an order, nor do 800 against the largest range allowed |
| Gas | A swap costs the same with one order in a range or many |

Tests show that bugs weren't found, not that there are none.

## Known limits

- **Spam ranges.** Orders at the minimum in many ranges make swaps cost more, and can make those in one direction wait for `clear`. The minimum prices this and doesn't stop it: whoever does it pays gas for each range and ties up the minimum in each, but gets it back by cancelling.
- **Swaps can wait for `clear`.** A swap clears up to 8 crossed ranges before it trades and up to 8 after. If one crosses more than 16, swaps back towards the rest revert with `ClearFirst` until they are cleared. Anyone can call `clear`, and until then no price change can undo those fills. Swaps the other way keep working and clear more, and placing, cancelling and claiming clear up to 2 each. Someone can cause this on purpose by funding an order in each range and moving the price through them.
- **Your price is public.** An order can be filled the moment the market moves past it.
- **New pools start empty.** Existing Uniswap pools can't add the hook, and in a pool with little liquidity the price is easy to move.

## If an exploit is under way

Nobody can pause the contract, so recovery depends on whitehats. They may rescue funds and send them to our 2-of-3 Safe,
which is live at the same address on every chain we support. The legal agreement that protects them is **planned but not
adopted yet**. See [Whitehat Safe Harbor](safe-harbor.md).

## Report a problem

Email support@asyncswap.org. Please don't open a public issue for a vulnerability.
