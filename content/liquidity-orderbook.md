# Liquidity orderbook (prototype)

`LiquidityOrderbook` is a separate Uniswap v4 hook for limit orders that wait as pool liquidity and earn LP fees. It is a prototype: it is unaudited, not deployed, and `AsyncSwap` doesn't use it.

## How an order works

1. **Place.** `place(key, tick, zeroForOne, amount)` adds your tokens to the pool, one tick spacing wide, in a range the price hasn't entered. The hook owns the liquidity and records your share.
2. **Wait.** Swaps that trade inside the range pay you LP fees.
3. **Fill.** When a swap takes the price all the way through, the hook removes the liquidity in that same swap and keeps the proceeds as PoolManager claims. The price coming back can't undo it.
4. **Get paid.** Anyone can call `claim(batch, owner)` to pay the owner of a filled order. The owner can also call `cancel(batch, asClaims)`, which works at any time.

Orders at the same range and side share one batch. They split its proceeds and fees by size, not by who came first. Fees earned before you join stay with those who were already there.

## If the price is already there

`place` only waits. It refuses a range the price has reached, with `PriceAlreadyThere`.

`swapAndPlace(key, tick, zeroForOne, amount)` trades first and rests what is left. You only need the token you sell.

For example, ETH is at $3,000 and you sell 10 ETH from $2,999 to $3,002:

1. **Swap.** It sells ETH into the pool until the price is just below $2,999. You get the USDC at once.
2. **Rest.** The range is now entirely above the price, so what is left waits there as ETH only.
3. **Fill.** It sells when the price rises back through the range.

Buying works the same way, up to the top of the range.

- **If everything trades** before the price gets there, nothing rests, and `batch` is 0.
- **A remainder below the minimum isn't taken.** It stays in your wallet, or comes back with ETH.
- **The end of the range is your limit**, before fees. The swap pays the pool's LP fee, so what trades right at the end nets slightly less than that price.
- **If the price hasn't reached the range**, it does the same as `place`.
- **Your swap can fill other orders** on its way, up to 8 ranges, like any swap.

## Compared with book orders

| | Book order (`AsyncSwap`) | Liquidity order (`LiquidityOrderbook`) |
|---|---|---|
| Fills from | Takers of the book | Any swap in the pool |
| Price | One exact price | The average across one tick spacing |
| Same price | First come, first served | Shared by size |
| Maker's fee | Pays 0.02% | Earns the pool's LP fee |
| Partial fill | Final | Can convert back until the price is all the way through |

The two don't trade with each other. The same tokens can't wait in both.

## Limits

- **A swap clears at most 8 ranges.** The next swap clears more, and anyone can call `clear(key, maxRanges)`. If the price returns before that, a range left over converts back and keeps waiting.
- **Swappers pay to clear orders.** Each range a swap clears costs it about 150,000 to 230,000 gas, however many orders are in it.
- **Only USDC pools.** The USDC address is set once, at deployment. Creating a pool without it reverts with `NotUsdcPool`. On Robinhood Chain it is USDG instead.
- **Small orders are refused.** An order must pay or ask for at least the minimum amount of USDC, also set at deployment, or `place` reverts with `OrderTooSmall`. This needs no price feed, because one side of every order is USDC. Everything you have in that range counts, so you can add a little to an order that is large enough.
- **A minimum doesn't stop spam, it prices it.** Orders at the minimum in many ranges still make swaps cost more and use up the 8. Whoever places them pays gas for each range and ties up at least the minimum in each, but gets it back by cancelling.
- **Only pools created with this hook work.** Existing pools can't add it.
- **Tokens that take a fee on transfer are refused**, and tokens whose balances change on their own aren't supported.

## Deploy

```sh
MINIMUM=10 forge script script/08_DeployLiquidityOrderbook.s.sol --rpc-url <rpc> --account <name> --sender <address>
```

This only simulates. Check what it prints, then add `--broadcast`. The PoolManager and dollar token come from [`script/Chains.sol`](../script/Chains.sol):

| Chain | Dollar token |
| --- | --- |
| Unichain (130) | USDC `0x078D782b760474a361dDA0AF3839290b0EF57AD6` |
| Robinhood Chain (4663) | USDG `0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168` |
| Arc (5042) | USDC `0x3600000000000000000000000000000000000000` |
| Base (8453) | USDC `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` |
| Unichain Sepolia (1301) | USDC `0x31d0220469e10c4E71834a79b1f276d740d3768F` |
| Robinhood Chain testnet (46630) | USDG `0x7E955252E15c84f5768B83c41a71F9eba181802F` |

- **`MINIMUM`** is in whole dollars, and is 10 if you leave it out.
- **For another chain or token**, set `POOL_MANAGER` and `USDC`.
- **All three are permanent.** A mistake means deploying again.
- **Arc has two forms of USDC**, and pools use both. The table has the ERC-20 form, with 6 decimals. Set `USDC=0x0000000000000000000000000000000000000000` for the native form, with 18. One deployment takes pools of one form only.

Then create a pool. `TOKEN` is the other token, or the zero address for ETH, and `PRICE` is dollars per token:

```sh
LIQUIDITY_ORDERBOOK=0x… TOKEN=0x… PRICE=3000 forge script script/09_CreateLiquidityPool.s.sol --rpc-url <rpc> --account <name> --sender <address>
```

Set `PRICE` to the market price, because the first swaps profit from any difference. `POOL_FEE` and `TICK_SPACING` are optional: 500 (0.05%) and 10. The pool starts with no liquidity.
