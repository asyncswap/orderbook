# Trade

An order sells one token in a narrow price range of a Uniswap v4 pool. It waits there as liquidity until a swap takes the price all the way through.

## Pick the pool and the range

| Input | What it means |
| --- | --- |
| `key` | The Uniswap pool. It must be one created with this hook |
| `tick` | The lower end of your range. It must be a multiple of the pool's tick spacing. See [prices and ticks](integrate.md#prices-and-ticks) |
| `zeroForOne` | `true` to sell `currency0`, `false` to sell `currency1` |
| `amount` | The most you sell |

The range is one tick spacing wide. With a spacing of 10 that is about 0.1%, and your average price is the middle of it.

Approve the contract to spend the token first. To sell ETH, send exactly `amount` with the call.

You only ever deposit the token you sell:

- **Selling `currency0`**, the range is above the price and fills as the price rises.
- **Selling `currency1`**, the range is below the price and fills as it falls.

## Wait for your price

Call `place(key, tick, zeroForOne, amount)`. It returns the `orderbook` your order is in, and what it took. Keep the tick orderbook number: with your address, it identifies the order.

`place` never trades at once. If the price has already reached the range, it reverts with `PriceAlreadyThere`.

## Trade now and rest the remainder

Call `swapAndPlace(key, tick, zeroForOne, amount)` if the price may already be there. For example, ETH is at $3,000 and you sell 10 ETH from $2,999 to $3,002:

1. **Swap.** It sells ETH into the pool until the price is just below $2,999. You get the USDC at once.
2. **Rest.** The range is now entirely above the price, so what is left waits there as ETH only.
3. **Fill.** It sells when the price rises back through the range.

Buying works the same way, up to the top of the range.

- **The end of the range is your limit**, before fees. The swap pays the pool's LP fee, so what trades right at the end nets slightly less than that price.
- **If everything trades**, nothing rests and `orderbook` is 0.
- **A remainder below the minimum isn't taken.** It stays in your wallet, or comes back with ETH.
- **If the price hasn't reached the range**, it does the same as `place`.

## While you wait

- **You earn LP fees** from swaps that trade inside your range, and nothing while the price is outside it.
- **A partial fill isn't final.** If the price turns back inside the range, what was sold is bought back. The order is filled only when the price has gone all the way through. After that, the price coming back can't undo it.

## Get paid

A filled order's proceeds wait in the contract. Anyone can call `claim(orderbook, owner)`, and it always pays the owner in tokens or ETH: the proceeds less a 0.02% fee, plus all the LP fees you earned.

## Cancel

Call `cancel(orderbook, asClaims)` at any time. You get what your order holds now, plus its fees:

- **Before the price arrives**, the token you deposited.
- **With the price inside the range**, some of each token, less 0.02% of what was sold.
- **After it filled**, the proceeds, less the 0.02% fee.

With `asClaims` set to `true` you receive Uniswap PoolManager claims instead of tokens. They reach you even if a token issuer has blocked your address or your contract can't receive ETH.

To change your price, cancel and place again. Orders don't expire.

## Who goes first

Orders at the same range and side share it. They split its proceeds and fees by size, not by who came first. Fees earned before you joined stay with those already there.

## Smallest order

An order must pay or ask for at least the minimum amount of USDC, set once at deployment, or it reverts with `OrderTooSmall`. Everything you have in that range counts, so you can add a little to an order that is large enough.

It must also ask for at least 5,000 of the token's smallest units, so that rounding the fee up doesn't take a real part of it. This only matters for tokens with very few decimals.

## Costs

- **0.02% of the proceeds** when your order fills, or of the part that sold if you cancel before that. Selling 1 ETH for 3,100 USDC costs 0.62 USDC, and in a 0.05% pool you earn about 1.55 USDC in LP fees.
- **Nothing** if you cancel before any of it sells.
- **The pool's LP fee** on whatever `swapAndPlace` trades at once.
- **Gas.**

## Good to know

- **Only USDC pools.** One side of every pool is USDC, or USDG on Robinhood Chain. A pool's fee is 0.05%, 0.3% or 1%.
- **Some tokens can't be used.** Tokens that take a fee on each transfer are refused, and tokens whose balances change by themselves aren't supported.
