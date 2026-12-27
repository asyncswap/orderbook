# Trade

Say what you want to buy or sell and your price. Your order trades at once with any orders that meet that price, and whatever is left waits in the book until someone fills it or you cancel it.

## Place an order

Call `place(base, quote, isBuy, amount, price, claims)`.

| Input | What it means |
| --- | --- |
| `base` | The token being priced, for example a stock or ETH |
| `quote` | The token it is priced in, for example USDC |
| `isBuy` | `true` to buy `base`, `false` to sell it |
| `amount` | What you pay: `quote` for a buy, `base` for a sell |
| `price` | The worst price you accept. See [how prices are written](integrate.md#prices) |
| `claims` | `None` to use tokens. See [trade in claims](#trade-in-claims) |

Approve the AsyncSwap contract to spend the token first. To pay in ETH, use the zero address as the token and send exactly `amount` with the call.

It returns the order left waiting, what you received at once, and what it gave back without taking.

You never get a worse price than the one you set, give or take one unit of rounding. If better orders are waiting, you get their price.

### Example

The book has 10 shares for sale at $250 and 10 more at $252. You place a buy of $10,000 at $251.

1. You buy the 10 shares at $250 for $2,500. They arrive in the same transaction, less the fee.
2. The shares at $252 cost more than your limit, so they stay.
3. Your other $7,500 waits in the book as a buy order at $251.

## Too small to wait

Each token can have a minimum, set once at deployment, for example $1 of USDC. What is left of your order waits only if what it pays and what it asks for both meet their minimums. It must also be able to earn at least one unit of the other token.

- **If nothing traded**, an order that is too small reverts with `OrderTooSmall`.
- **If some traded**, the small remainder isn't taken from you. It stays in your wallet, or comes back with ETH.
- **A trade crosses at most 256 prices.** If more are in the way, it stops and the rest isn't taken. Place it again to continue.

## Who goes first

The best price is always filled first. At the same price, the earliest order is filled first.

## Get paid

When your order is filled, what you earned waits in the contract until someone calls `claim(order)`. Anyone can call it, and it always pays the order's owner, so an app or a bot can do it for you. You can claim while the order is still partly open.

## Cancel

Call `cancel(order, asClaims)` at any time. You get back what hasn't sold, and you are paid for what has. With `asClaims` set to `true`, both come as [PoolManager claims](#trade-in-claims), whatever the order says. Claims always arrive, so you can leave even if a token issuer has blocked your address or your contract can't receive ETH.

To change your price, cancel and place a new order. It joins the back of the queue at its new price.

Orders don't expire.

## Trade in claims

If you trade often, you can leave your money in Uniswap's PoolManager between trades. The PoolManager gives you a balance for it, called ERC-6909 claims. One claim is always worth one unit of the token or ETH behind it.

| `claims` | You pay with | You are paid in |
| --- | --- | --- |
| `None` | Tokens or ETH | Tokens or ETH |
| `Receive` | Tokens or ETH | Claims |
| `Pay` | Claims | Tokens or ETH |
| `Both` | Claims | Claims |

A usual path is to start with `Receive`, keep trading with `Both`, and finish with `redeem(currency, amount)`, which turns claims into tokens or ETH.

- **It is cheaper.** In our tests a fill took about 103,000 gas instead of 170,000, and a claim 67,000 instead of 109,000.
- **Approve once.** Call `setOperator(asyncSwap, true)` on the PoolManager, or `approve` for an exact amount. An operator can move all your claims.
- **An order keeps its choice.** How it pays you is fixed when you place it, and the person calling `claim` can't change it. Only you can choose differently, when you cancel.
- **Most wallets don't show claims.** Read `balanceOf(you, id)` on the PoolManager. The id is the token's address as a number, and 0 for ETH.

## Fees

Each side pays 0.02% of what it receives, rounded up. Placing, claiming and cancelling have no fee besides gas.

## Good to know

- **An order needs someone on the other side.** It fills when another order crosses it or a filler takes it. Uniswap pool liquidity doesn't fill it by itself.
- **Some tokens can't be used.** Tokens that take a fee on each transfer are refused.
- **Balances that change by themselves aren't tracked.** If a token rebases, for example after a stock split, open orders keep their old amount and price. Cancel them first.
