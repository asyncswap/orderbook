# Security

**This is an unaudited prototype and is not deployed.** Earlier audits and proofs covered a different protocol. See the [audit scope](../audit/AUDIT_SCOPE.md).

## What you trust

- **The Orderbook code.** It can't be upgraded or paused. A bug can't be patched, only replaced by a new deployment.
- **Uniswap v4's PoolManager**, which holds every deposit.
- **The tokens you trade.** An issuer that can freeze or block an address can do it here too. A blocked owner can still cancel into PoolManager claims and leave, and nobody else's order is affected. An issuer that can mint without limit can do worse: see the first of the [known limits](#known-limits).

Nobody else can cancel your order. Anyone can `claim` a filled one for you, and it pays only you.

## How reentrancy is handled

Tokens and ETH payouts can run other people's code. Two things keep that safe:

1. **The contract updates its own records before it calls anyone.** By the time other code runs, the order or payout is already recorded, so it can't happen twice.
2. **The PoolManager settles the bill.** If the contract owes or is owed anything when the transaction ends, everything reverts.

A swap that fills orders never moves their tokens or calls their owners. It keeps the proceeds as claims, so one owner can't make other people's swaps fail.

## How it is tested

All of it is in [`test/Orderbook.t.sol`](../test/Orderbook.t.sol), and runs with a token and with ETH.

| Test | What it checks |
| --- | --- |
| Random sequences | After random orders, swaps and cancels, every order is backed and everyone can leave |
| Range ends | Fills happen exactly when the price passes the end of a range, and not one step before |
| Limit price | Random `swapAndPlace` calls never trade worse than the end of the range, less the pool's fee |
| Reentrancy | An owner who swaps through orders while being paid can't change what anyone gets |
| Gas | A swap costs the same with one order in a range or many |

Tests show that bugs weren't found, not that there are none.

## Known limits

- **A hostile token can freeze its own pool.** Whoever can mint a token without limit can donate so much of it to the pool, while the price is inside a range, that the fees no longer fit in Uniswap's numbers. Orders waiting in that range then can't be cancelled, even into claims, and swaps through it fail. In a pool with a 100% fee, a swap can do the same. The attacker can't take the funds, filled orders can still be claimed, and other pools aren't affected. Trade only tokens you trust.
- **Spam ranges.** Orders at the minimum in many ranges make swaps cost more and use up the 8 that one swap clears. The minimum prices this and doesn't stop it: whoever does it pays gas for each range and ties up the minimum in each, but gets it back by cancelling.
- **A range left over can turn back.** If a swap crosses more than 8 ranges, the rest aren't final until the next swap or a call to `clear`.
- **Your price is public.** An order can be filled the moment the market moves past it.
- **New pools start empty.** Existing Uniswap pools can't add the hook, and in a pool with little liquidity the price is easy to move.

## If an exploit is under way

Nobody can pause the contract, so recovery depends on whitehats. They may rescue funds and send them to our 2-of-3 Safe,
which is live at the same address on every chain we support. The legal agreement that protects them is **planned but not
adopted yet**. See [Whitehat Safe Harbor](safe-harbor.md).

## Report a problem

Email support@asyncswap.org. Please don't open a public issue for a vulnerability.
