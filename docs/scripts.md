# Run the scripts

There is one script for each step, in [`script/`](../script). Each reads plain values from the environment. Without `--broadcast` it only simulates, so try that first.

```sh
export ASYNC_SWAP=0x… BASE=0x… QUOTE=0x…
export WALLET="--rpc-url <rpc> --account <name> --sender <address>"
```

In zsh, the default shell on macOS, write `${=WALLET}` instead of `$WALLET` in the commands below.

Use the zero address as `BASE` to trade ETH.

| Step | Command |
| --- | --- |
| Deploy | `POOL_MANAGER=0x… FEE_RECIPIENT=0x… MINIMUM_TOKENS=<usdc> MINIMUM_AMOUNTS=1 forge script script/00_Deploy.s.sol $WALLET` |
| Create a Uniswap pool | `PRICE=250 forge script script/01_InitializePool.s.sol $WALLET` |
| Place an order | `SIDE=sell AMOUNT=100 PRICE=250.25 forge script script/02_PlaceOrder.s.sol $WALLET` |
| Place one through Uniswap | `SIDE=sell AMOUNT=40.5 PRICE=250 forge script script/03_Swap.s.sol $WALLET` |
| Fill orders | `SIDE=buy AMOUNT=20000 PRICE=251 forge script script/04_FillOrder.s.sol $WALLET` |
| Claim | `ORDER_BLOCK=<block> forge script script/05_ClaimOrder.s.sol $WALLET` |
| Cancel | `ORDER_BLOCK=<block> forge script script/06_CancelOrder.s.sol $WALLET` |
| Redeem claims | `TOKEN=0x… forge script script/07_Redeem.s.sol $WALLET` |

- **Steps 08 and 09** deploy the `LiquidityOrderbook` prototype and create a pool for it. See [liquidity orderbook](liquidity-orderbook.md#deploy).
- **To use claims**, add `CLAIMS=pay`, `receive` or `both` when you place or fill. Through Uniswap, only `receive` works. See [trade in claims](trade.md#trade-in-claims).
- **`AMOUNT` is what you pay**, in whole tokens: quote for a buy, base for a sell.
- **The pool is only needed for step 03.** The order book needs no setup.
- **`ORDER_BLOCK`** is the block the order was placed in. Forge prints it after broadcasting. If that block has several orders, the script lists their ids: set `ORDER_ID` to yours.
- **To cancel into claims**, which always arrive, run step 06 with `CLAIMS=receive`.
- **Deploying is permanent.** The fee recipient, PoolManager and minimums can't be changed later. The script refuses a fee recipient with no code, because it should be the Safe.
