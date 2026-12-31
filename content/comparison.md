# Compared with other hooks

OpenZeppelin and Uniswap have each published a limit order hook for Uniswap v4. All three use the same idea: an order is liquidity one tick spacing wide, and the hook removes it once the price has gone through.

None is best at everything. Orderbook is built for swaps that run into many orders. OpenZeppelin's is cheaper to place and claim, works with more pairs, and has had audits.

| | Orderbook | [OpenZeppelin `LimitOrderHook`](https://github.com/OpenZeppelin/uniswap-hooks/blob/b5f10574f943911635754dd76ed6ce95858b7d93/src/general/LimitOrderHook.sol) | [Uniswap `LimitOrder` example](https://github.com/Uniswap/v4-periphery/blob/1ca56ab7abc456a46e08b6ca6180bd68ec6a4770/contracts/hooks/examples/LimitOrder.sol) |
| --- | --- | --- | --- |
| What it is | A contract to deploy | A base contract to build on | An example from 2024, for an older v4 interface |
| Audits | None | Reports for v1.1.0. The code has changed since | None that we know of |
| Pairs | One side must be USDC | Any two ERC-20 tokens | Any two ERC-20 tokens |
| ETH | Yes | No | No |
| Fee on a filled order | 0.02% of its proceeds, also on the part sold if cancelled | None | None |
| Pool fees | 0.05%, 0.3% or 1% | Any | Any |
| Price already in the range | `swapAndPlace` trades, then rests the remainder | Reverts | Reverts |
| Ranges cleared by one swap | At most 8. The rest are cleared before the next swap trades | All of them | All of them |
| Smallest order | A minimum in USDC | None | None |
| Fees when you cancel | Your share | Your share | Go to those who stay, unless you are the last |
| Joining a range that has earned fees | Works, and you get none of the earlier fees | The same | Can revert with `InRange` |
| Who can collect a filled order | Anyone, always to its owner | Its owner, to any address | Its owner, to any address |

## Limit orders as a liquidity position

All four hooks here start from the same idea, the one in [how orders work](protocol.md#orders-are-liquidity): an order is a Uniswap v4 position one tick spacing wide, holding a single token. A swap that takes the price through the range sells that token for the other. What makes it a limit order and not an ordinary position is that the hook steps in once the price has crossed, removes the position, and keeps the proceeds for the maker, so the price turning back can't buy them in again.

Where they differ is how much of that removal one swap does, and what becomes of the orders a swap leaves behind.

- **Orderbook** removes crossed ranges in the swap itself: up to 8 before it trades and 8 after. Anything past that waits, and is cleared by the next swap, by `place`, `cancel` or `claim`, or by a direct `clear`. A fill is final once its range is cleared, and a swap that would move the price back through ranges still waiting reverts with `ClearFirst` until someone clears them, so the price coming back can't undo a crossed order.
- **[Zora's limit order book](https://github.com/ourzora/zora-protocol/tree/main/packages/limit-orders)** is a separate contract, not the hook itself. On its newer pools the hook calls it after each swap, and it fills up to 50 orders. Orders past that wait for a third party to fill them, who is paid the order's accrued LP fees for doing so. A later swap can move the price back through orders still waiting, so until a filler reaches them a crossed order can be left unfilled.
- **OpenZeppelin** and the **Uniswap example** remove every crossed order in the same swap. There are no leftovers to chase, but a swap through many orders does all of that work at once, which is the cost in the [gas](#gas) table above.

So the choice is between clearing everything in one swap and capping the work per swap. A cap keeps a single swap cheap when it crosses many orders, at the price of orders that wait to be cleared. Orderbook caps the work but guards the gap, by refusing a swap back through orders still waiting; the others either don't cap, or leave that gap for third parties to close.

Zora isn't in the tables above: it prices and pays out through its own pools and token model, so a like-for-like gas or fee row would mislead.

## Gas

What each transaction costs, after refunds:

| | Orderbook | OpenZeppelin | Uniswap example |
| --- | --- | --- | --- |
| Place, first at a range | 418,000 | 342,000 | 306,000 |
| Place, joining others | 170,000 | 156,000 | 143,000 |
| Claim | 114,000 | 93,000 | 82,000 |
| Cancel | 140,000 | 129,000 | 129,000 |
| Swap that meets no orders | 144,000 | 142,000 | 142,000 |
| Swap over 20,000 empty ticks | 189,000 | 231,000 | 9,165,000 |
| Swap through 1 range with orders | 320,000 | 326,000 | 331,000 |
| Swap through 8 | 1,308,000 | 1,290,000 | 1,158,000 |
| Swap through 50 | 3,334,000 | 7,082,000 | 6,128,000 |
| Swap through 200 | 10,979,000 | 27,796,000 | 23,930,000 |

The Orderbook column was measured before swaps also cleared ranges before trading, and before placing, cancelling and claiming looked for ranges left over. That adds about 5,500 gas to a swap that meets no orders, 17,500 to placing or cancelling and 21,500 to claiming. The table needs measuring again.

In all three, the number of orders in a range makes no real difference to a swap.

Past 8 ranges Orderbook is cheaper because it does less: it clears 8 and leaves the rest for the next swap or for `clear`. Someone pays for those later. Their fills are final, but past 16 ranges a swap back through them waits until the rest are cleared.

## How we measured

- One pool for each hook, with two 18-decimal tokens, a 0.05% fee and a tick spacing of 10. The same background liquidity, order sizes and price moves.
- The same v4-core and compiler settings for all three: Solidity 0.8.26, optimizer at 10,000 runs.
- Each call is its own transaction. Every hook had already placed and filled orders, so one-time setup isn't counted.
- The versions are the commits linked above, measured on 2026-12-27, and claiming from Orderbook again on 2026-12-28. We changed only the interfaces in Uniswap's example, so that it compiles with today's v4.
- Gas on other networks and with other tokens will differ.
