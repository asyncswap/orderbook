# Integrate

Everything goes through one contract. Its address on each network is in [Deployments](deployments.md).

## Prices

A price is in quote units per base unit, times 1e30. For a price people read, such as 250 USDC per share:

```
price = humanPrice × 10 ^ (30 + quoteDecimals − baseDecimals)
```

With 18 decimals for the share and 6 for USDC, $250 is `250 × 10^18`.

A price can have at most **6 significant digits**: 1234.56 is fine and 1234.567 reverts with `InvalidPrice`. Round before you send it. The same number is used for buys and sells.

## Pairs

(stock, USDC) and (USDC, stock) are two separate books. **Always put the token being priced first**, or your orders won't meet anyone else's.

ETH is the zero address, as in Uniswap v4. The zero address always means the chain's own gas token, which on Arc is USDC.

## Read

| Call | Returns |
| --- | --- |
| `best(base, quote, isBuy)` | The best price on that side, and how much waits there. Zeros if it is empty |
| `depth(base, quote, isBuy, price)` | How much waits at one price |
| `status(order)` | What is left of an order, and what its owner can claim now |
| `fees(currency)` | Fees waiting to be collected |

Amounts waiting are in what those orders pay: base for sell orders, quote for buy orders.

To quote a trade, simulate `fill` with `eth_call`. `fillAll` reverts instead if the book can't take the whole amount.

## Keep the order

`claim`, `cancel` and `status` take the whole order, not an id. Save it from the `OrderPlaced` event:

```solidity
struct Order {
    address owner;
    Currency base;
    Currency quote;
    bool isBuy;
    uint128 amount; // what was left to wait
    uint256 price;
    bool receiveClaims; // how its owner is paid
    uint32 index; // its place in the queue at this price
}
```

Its id is `keccak256(abi.encode(order))`.

## Rebuild the book from events

| Event | What to do |
| --- | --- |
| `OrderPlaced(id, owner, order)` | Add the order to the back of the queue at its price |
| `LevelFilled(base, quote, taker, isBuy, price, amount, paid)` | Take `amount` from the front of that queue, order by order, in `index` order |
| `OrderCancelled(id, amount)` | Remove the order. `amount` is what was returned |
| `OrderClaimed(id, proceeds)` | The owner was paid. `proceeds` is before the fee, and only since the last claim |

- **There is no event per filled order.** That is why filling thousands costs the same as filling one. Work out each order's share from the queue, or read `status`.
- **A new order emits its fills first.** It emits `OrderPlaced` only if something is left to wait, which may be nothing: see [too small to wait](trade.md#too-small-to-wait).
- **What a Uniswap swap can't place comes back as claims.** A remainder that can't wait goes to the owner as PoolManager claims, because the swapper hasn't paid yet when it is returned.
- `isBuy` in `LevelFilled` is the side of the orders that were filled, not the taker's.

## Through Uniswap

AsyncSwap is also a Uniswap v4 hook. In a pool that uses it, an exact-input swap with this hook data places an order:

```solidity
hookData = abi.encode(owner, base, price, receiveClaims);
```

- `receiveClaims` is `false` to pay the owner in tokens or ETH, and `true` for [claims](trade.md#trade-in-claims).
- The order belongs to `owner`, who also receives whatever trades at once.
- The swapper receives nothing, so set the router's minimum output to zero. The order's price is the protection.
- Exact-output swaps revert.
- A swap with no hook data is a normal Uniswap swap. It doesn't use the book.

## Common mistakes

- Swapping the two tokens, which opens a different book.
- Using the token's decimals for `price` instead of the formula above.
- Sending ETH that doesn't match: `place` needs exactly `amount`, and `fill` and `fillAll` need exactly `amountIn`, or none for a flash fill or when paying in claims. Anything else reverts with `WrongValue`.
- Showing only token balances to someone who trades in claims. Add their PoolManager `balanceOf`.
- Waiting for proceeds without calling `claim`.
