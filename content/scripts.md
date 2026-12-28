# Run the scripts

The scripts in [`script/`](../script) cover everything `Orderbook` does, from deploying it to claiming an order. Each reads plain values from the environment. Without `--broadcast` it only simulates, so try that first and check what it prints.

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
- **The 0.02% fee goes to the Async Swap Safe**, `0x0d8531E559B01b15b4415B2fBFdC6C92b25337f7`. It isn't on the testnets, so set `FEE_RECIPIENT` there.
- **All of these are permanent.** A mistake means deploying again.
- **Arc has two forms of USDC**, and pools use both. The table has the ERC-20 form, with 6 decimals. Set `USDC=0x0000000000000000000000000000000000000000` for the native form, with 18. One deployment takes pools of one form only.

## Create a pool

`TOKEN` is the other token, or the zero address for ETH, and `PRICE` is dollars per token:

```sh
ORDERBOOK=0x… TOKEN=0x… PRICE=3000 forge script script/01_CreatePool.s.sol $WALLET
```

Set `PRICE` to the market price, because the first swaps profit from any difference. `POOL_FEE` and `TICK_SPACING` are optional: 500 (0.05%) and 10. The fee can only be 500, 3000 (0.3%) or 10000 (1%). The pool starts with no liquidity.

## Set the pool

The remaining scripts find the pool from these. Add `POOL_FEE` and `TICK_SPACING` if you changed them:

```sh
export ORDERBOOK=0x… TOKEN=0x…
```

Amounts and prices are in whole tokens and dollars, like `0.5` or `3100`.

## Place an order

To sell 1 ETH at $3,100 or better:

```sh
SIDE=sell AMOUNT=1 PRICE=3100 forge script script/02_PlaceOrder.s.sol $WALLET
```

To buy with 2,900 USDC at $2,900 or better:

```sh
SIDE=buy AMOUNT=2900 PRICE=2900 forge script script/02_PlaceOrder.s.sol $WALLET
```

- **`AMOUNT`** is what you pay: dollars to buy, `TOKEN` to sell. The script approves it if needed.
- **`PRICE`** picks the nearest range that is nowhere worse than it, so the order can wait at a slightly better price.
- **Keep the number it prints.** It is the tick orderbook your order is in, and you need it to claim or cancel. If someone else opens one first, yours will differ: the `OrderPlaced` event has the final one.

If the price is already there, the script stops and points you to the next one.

## Swap, then place the rest

This trades at once until the price reaches yours, then leaves the rest waiting there. The settings are the same:

```sh
SIDE=sell AMOUNT=2 PRICE=2850 forge script script/03_SwapAndPlace.s.sol $WALLET
```

The swap also pays the pool's fee, which can take what you get slightly below `PRICE`.

## Swap

This is an ordinary swap through Uniswap's Universal Router, and it fills the orders it goes through:

```sh
SIDE=buy AMOUNT=3000 MIN_RECEIVED=0.99 forge script script/04_Swap.s.sol $WALLET
```

- **`MIN_RECEIVED`** is the least you accept: `TOKEN` if you buy, dollars if you sell. Below it, the swap fails.
- **In a pool with little liquidity**, pay less than the orders waiting there. A larger swap uses them all up and pushes the price to its limit.
- **For a chain not in the script**, set `UNIVERSAL_ROUTER`.

## Claim a filled order

```sh
NUMBER=1 forge script script/05_ClaimOrder.s.sol $WALLET
```

Anyone can run it for someone else by setting `OWNER`. It always pays the owner.

## Cancel an order

```sh
NUMBER=1 forge script script/06_CancelOrder.s.sol $WALLET
```

This takes out the whole order. Without `--broadcast`, it shows what you would get now. Set `AS_CLAIMS=true` to be paid in PoolManager claims, which reach you even if a token refuses to pay you.

## Clear ranges a swap left

One swap fills at most 8 ranges. This fills the others the price has passed, and anyone can run it:

```sh
forge script script/07_Clear.s.sol $WALLET
```

`RANGES` is the most to clear, and is 50 if you leave it out.

## Send the fees to the Safe

```sh
forge script script/08_CollectFees.s.sol $WALLET
```

Anyone can run it, and it always pays the fee recipient. It sends the dollar token's fees. For the others, set `CURRENCY` to the token, or to the zero address for ETH.
