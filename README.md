![Async Swap: an order book on Uniswap v4](content/assets/async-swap-banner.png)

# Orderbook

An on-chain order book for trading any size, peer to peer.

1. **Place an order.** Say what you're selling and your price. It trades at once with any orders that meet your price, and
   the rest waits in the book.
2. **Someone fills it**, in full or in part, best price first and then first come, first served.
3. **Claim** what sold, or **cancel** at any time and take back what hasn't.

Each side pays 0.02% of what it receives. There is no admin, no upgrade and no pause.

## Built for large orders

Filling a price level costs the same gas whether one order is waiting there or a thousand, so a $5M order can clear a
thousand small ones in one transaction. A market maker can just as well fill one $5M order.

This works because every order at a level has exactly the same price. A fill moves one counter along the queue and touches
no order. Each maker's share is worked out when they claim. The idea comes from Warp (Poon and Jeffrey, SBC 2023).

Each *price level* crossed does cost gas, so an order that crosses hundreds of levels may need several transactions.

## The contract

The contract is [`src/AsyncSwap.sol`](src/AsyncSwap.sol), and the queues and prices are in [`src/Book.sol`](src/Book.sol).

| Function | Who | What it does |
| --- | --- | --- |
| `place(base, quote, isBuy, amount, price, claims)` | Maker | Trades what it can, and leaves the rest in the book |
| `fill(base, quote, isBuy, amountIn, limit, claims, data)` | Anyone | Trades with the book and leaves nothing in it |
| `fillAll(base, quote, isBuy, amountIn, limit, claims, data)` | Anyone | The same, but trades all of `amountIn` or nothing |
| `claim(order)` | Anyone | Pays the order's owner for what has sold |
| `cancel(order, asClaims)` | Maker | Returns what is left and pays what has sold |
| `redeem(currency, amount)` | Anyone | Turns your PoolManager claims into tokens or ETH |
| `collect(currency)` | Anyone | Sends fees to the fixed fee recipient |

- **Prices** are in quote units per base unit, times 1e30, with at most 6 significant digits (250, or 1234.56).
- **Amounts** are what you pay: quote for a buy, base for a sell.
- **The pair's order matters.** (stock, USDC) and (USDC, stock) are separate books. Always put the stock first.
- **ETH** is the zero address, as in Uniswap v4. Send it with `place` or `fill`; what `fill` doesn't use comes back.
- **Claims.** Each side of a trade can move as Uniswap v4 ERC-6909 claims instead of tokens: `claims` is `None`, `Pay`,
  `Receive` or `Both`. Trading in claims costs about 40% less gas and calls nobody's code. Approve AsyncSwap on the
  PoolManager to pay with them.
- **Too small to wait.** What is left of an order waits only if it meets each token's minimum, set at deployment, and
  can earn at least one unit. Otherwise it comes back to you, and an order that trades nothing reverts `OrderTooSmall`.
- **At most 256 prices per trade.** A trade stops there and returns the rest, so orders at many prices can't make it run out
  of gas. Send it again to continue.
- **To change a price**, cancel and place again.

**Fillers don't need money up front.** Pass `data` to `fill` and implement [`IFiller`](src/IFiller.sol): you get the tokens
first, sell them anywhere, and then pay. If you owe ETH, pay it to the PoolManager with
`settleFor{value: owed}(asyncSwap)`. The [tests](test/AsyncSwap.t.sol) include one that sells into a Uniswap pool.

**It is also a Uniswap v4 hook.** In a pool that uses it, a swap with `hookData = abi.encode(owner, base, price,
receiveClaims)` places an order. What trades at once goes to `owner`, so the router's minimum output must be zero. A swap
without hook data is a normal Uniswap swap and does not use the book.

## What it leaves out

- **Tokens that charge a fee on transfer** can't be deposited.
- **Token balances that rebase**, for example after a stock split. Orders do not adjust.
- **Tokens with few decimals.** Amounts round by one unit, which is worth nothing with 6 decimals and a lot with 0.

## Scripts

One per step. Settings come from the environment, in whole tokens, and are described in
[`script/Step.sol`](script/Step.sol). Without `--broadcast` a script only simulates.

| Script | Settings besides `ASYNC_SWAP`, `BASE` and `QUOTE` |
| --- | --- |
| `00_Deploy` | Only `POOL_MANAGER`, `FEE_RECIPIENT`, `MINIMUM_TOKENS` and `MINIMUM_AMOUNTS` |
| `01_InitializePool` | `PRICE`. Only needed for step 03 |
| `02_PlaceOrder` | `SIDE`, `AMOUNT`, `PRICE` |
| `03_Swap` | `SIDE`, `AMOUNT`, `PRICE`. The same order, sent through Uniswap's Universal Router |
| `04_FillOrder` | `SIDE`, `AMOUNT`, `PRICE` |
| `05_ClaimOrder` | `ORDER_BLOCK`, the block the order was placed in. Not `BASE` or `QUOTE` |
| `06_CancelOrder` | `ORDER_BLOCK`. Not `BASE` or `QUOTE` |
| `07_Redeem` | `TOKEN`, and `AMOUNT` unless you want all of it. Not `BASE` or `QUOTE` |
| `08_DeployLiquidityOrderbook` | Only `MINIMUM`, in dollars. For the [`LiquidityOrderbook`](content/liquidity-orderbook.md) prototype |
| `09_CreateLiquidityPool` | Only `LIQUIDITY_ORDERBOOK`, `TOKEN` and `PRICE` |

`CLAIMS=pay`, `receive` or `both` makes steps 02 and 04 use claims. Step 03 takes only `receive`.

```sh
export ASYNC_SWAP=0x… BASE=0x… QUOTE=0x…
SIDE=sell AMOUNT=100 PRICE=250.25 forge script script/02_PlaceOrder.s.sol --rpc-url <rpc> --account <name> --sender <address> --broadcast
```

## Develop

```sh
git clone --recursive https://github.com/asyncswap/orderbook
cd orderbook
forge test
```

[`test/Reentrancy.t.sol`](test/Reentrancy.t.sol) calls back into the contract from flash fills, token transfers and ETH
payouts, and checks that no function writes storage after it has called another contract.

[`test/Differential.t.sol`](test/Differential.t.sol) runs the same actions on the real book and on a plain one that fills
orders one at a time, and compares them after each. Forge picks the actions at random.
[Concolity](https://github.com/asyncswap/concolity) also solves for the branches random actions miss, and lists those no
test takes:

```sh
concolity explore --only Differential
concolity coverage
```

The contract is **unaudited** and not deployed. The guides are in [`content/`](content), and [`docs/`](docs) builds them into a
website. The earlier protocol, v2, its deployments and its audits are in
[asyncswap/contracts](https://github.com/asyncswap/contracts).

If the contract is being exploited, see [Whitehat Safe Harbor](content/safe-harbor.md): where to send rescued funds, and the
agreement we plan to adopt.
