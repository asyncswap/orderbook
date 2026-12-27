# Run the scripts

Two scripts in [`script/`](../script) set up the order book. Each reads plain values from the environment. Without `--broadcast` it only simulates, so try that first and check what it prints.

```sh
export WALLET="--rpc-url <rpc> --account <name> --sender <address>"
```

In zsh, the default shell on macOS, write `${=WALLET}` instead of `$WALLET` in the commands below.

## Deploy

```sh
MINIMUM=10 forge script script/00_Deploy.s.sol $WALLET
```

The PoolManager and dollar token come from [`script/Chains.sol`](../script/Chains.sol):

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

## Create a pool

`TOKEN` is the other token, or the zero address for ETH, and `PRICE` is dollars per token:

```sh
LIQUIDITY_ORDERBOOK=0x… TOKEN=0x… PRICE=3000 forge script script/01_CreatePool.s.sol $WALLET
```

Set `PRICE` to the market price, because the first swaps profit from any difference. `POOL_FEE` and `TICK_SPACING` are optional: 500 (0.05%) and 10. The pool starts with no liquidity.
