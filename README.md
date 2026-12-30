![Async Swap: an order book on Uniswap v4](content/assets/async-swap-banner.png)

# Orderbook

> [!CAUTION]
> **This contract is unaudited. Do not use it with real funds.** It is a prototype and is not deployed on any network. A bug
> could lose everything you deposit, and nobody can pause the contract or patch it. See [Security](content/security.md).

Limit orders that wait as Uniswap v4 liquidity and earn LP fees as they fill.

1. **Place an order.** Deposit one token in a narrow range above or below the price.
2. **Any swap fills it.** When the price goes all the way through your range, the hook takes the liquidity out in that same
   swap. The price coming back can't undo it.
3. **Claim** the proceeds, or **cancel** at any time.

An order pays 0.02% of what it sold for, which goes to the Async Swap Safe. There is no admin, no upgrade and no pause.

## The contract

The contract is [`src/Orderbook.sol`](src/Orderbook.sol).

| Function | Who | What it does |
| --- | --- | --- |
| `place(key, tick, zeroForOne, amount)` | Maker | Waits in a range the price hasn't reached |
| `swapAndPlace(key, tick, zeroForOne, amount)` | Maker | Trades up to the end of the range first, then rests what is left |
| `claim(orderbook, owner)` | Anyone | Pays the owner of a filled order |
| `cancel(orderbook, asClaims)` | Maker | Returns what the order holds now, with its fees |
| `clear(key, maxRanges)` | Anyone | Finishes ranges a large swap left behind |
| `collect(currency)` | Anyone | Sends the fees in a currency to the Safe |

- **A range** is one tick spacing wide. With a spacing of 10, that is about 0.1%.
- **Orders at the same range share it**, by size. A swap pays for each range it crosses, not for each order.
- **A swap clears at most 8 ranges**, before it trades and again after. If more are left, swaps back through them wait until they are cleared, which anyone can do with `clear`. Placing, cancelling and claiming clear up to 2 each.
- **Until the price is all the way through**, a partial fill can turn back.
- **Only USDC pools** (USDG on Robinhood Chain), created with this hook and a fee of 0.05%, 0.3% or 1%. Orders have a minimum size in USDC.

[How it works](content/protocol.md) explains the design, and [Trade](content/trade.md) goes through an order step by step.

## Why another one

OpenZeppelin and Uniswap have published hooks built on the same idea. We ran all three in the same pool:

| Gas | Orderbook | OpenZeppelin | Uniswap example (2024) |
| --- | --- | --- | --- |
| Swap through 50 ranges with orders | **3.3M** | 7.1M | 6.1M |
| Swap through 1 range with orders | 320,000 | 326,000 | 331,000 |
| Place, first at a range | 418,000 | 342,000 | **306,000** |
| Claim | 114,000 | 93,000 | **82,000** |

- **What Orderbook adds:** a limit on what one swap has to clear, ETH, a minimum order size, and `swapAndPlace` for when the
  price is already there.
- **What it gives up:** placing and claiming cost more, one side must be USDC, and ranges a swap leaves behind aren't final
  until they are cleared. OpenZeppelin's has also had audits, and this has had none.

See the [full comparison](content/comparison.md) and how we measured it.

## Scripts

| Script | Settings |
| --- | --- |
| `00_Deploy` | `MINIMUM`, the smallest order in dollars |
| `01_CreatePool` | `ORDERBOOK`, `TOKEN` and `PRICE` |
| `02_PlaceOrder` | `SIDE`, `AMOUNT` and `PRICE` |
| `03_SwapAndPlace` | The same, for when the price is already there |
| `04_Swap` | `SIDE`, `AMOUNT` and `MIN_RECEIVED` |
| `05_ClaimOrder` | `NUMBER`, and `OWNER` if it isn't you |
| `06_CancelOrder` | `NUMBER` |
| `07_Clear` | `RANGES`, the most to clear |
| `08_CollectFees` | `CURRENCY`, unless it is the dollar token |

`02` to `04` and `07` also need `ORDERBOOK` and `TOKEN`. `05`, `06` and `08` need only `ORDERBOOK`.

Without `--broadcast` a script only simulates. See [Run the scripts](content/scripts.md).

## Develop

```sh
git clone --recursive https://github.com/asyncswap/orderbook
cd orderbook
forge test
```

The tests include random sequences of orders, swaps and cancels, after which everyone must be able to withdraw. For a longer
run:

```sh
FOUNDRY_PROFILE=deep forge test
```

The guides are in [`content/`](content), and [`docs/`](docs) builds them into a website. The earlier protocol, v2, its
deployments and its audits are in [asyncswap/contracts](https://github.com/asyncswap/contracts).

If the contract is being exploited, see [Whitehat Safe Harbor](content/safe-harbor.md): where to send rescued funds, and the
agreement we plan to adopt.
