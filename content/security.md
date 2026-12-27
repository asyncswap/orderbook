# Security

**This version is unaudited and not deployed.** Earlier audits and proofs covered a different protocol. See the [audit scope](../audit/AUDIT_SCOPE.md).

## What you trust

- **The AsyncSwap code.** It can't be upgraded or paused. A bug can't be patched, only replaced by a new deployment.
- **Uniswap v4's PoolManager**, which holds every deposit.
- **The tokens you trade.** An issuer that can freeze or block an address can do it here too. A blocked owner can still cancel into PoolManager claims and leave, and nobody else's order is affected.

Nobody else can touch your order. The fee recipient can only receive fees.

## How reentrancy is handled

Tokens and ETH payouts can run other people's code, and a flash fill does so on purpose. Two things keep that safe:

1. **The contract updates its own records before it calls anyone.** By the time other code runs, the fill, claim or cancel is already recorded, so it can't happen twice.
2. **The PoolManager settles the bill.** If the contract is owed anything when the transaction ends, everything reverts.

[Claims](trade.md#trade-in-claims) avoid the question: moving them runs nobody's code. A payment in claims can only come from the caller's own balance, and approving AsyncSwap never lets anyone else spend yours.

There is no reentrancy lock, because fillers are allowed to trade inside a callback.

## How it is tested

| Test | What it checks |
| --- | --- |
| [Plain book comparison](../test/Differential.t.sol) | Random actions run on the real book and on a simple one that fills orders one at a time. Every amount must match |
| [Reentrancy](../test/Reentrancy.t.sol) | Random calls back into the contract, nested inside each other, from flash fills, token transfers and ETH payouts |
| [Order of effects](../test/Reentrancy.t.sol) | No function writes storage after it has called another contract |
| [Solvency](../test/AsyncSwap.t.sol) | After long random sequences, every deposit is backed and everyone can leave |
| [Book properties](../test/BookProperties.t.sol) | Prices map to slots and back exactly and in order, fees and rounding never favor the caller, a queue pays like one filled order by order, and the best price is found |

Static analysis with Slither and Aderyn reports nothing that needs a change. Symbolic proofs with Halmos timed out on the multiply-divide math, so those properties are fuzzed instead.

The comparisons run with a token and with ETH, and mix payments in tokens and in claims. [Concolity](https://github.com/asyncswap/concolity) also solves for inputs that reach branches random tests miss.

Tests show that bugs weren't found, not that there are none.

## Known limits

- **Spam levels.** Someone can place minimum-size orders at many prices, or fill orders down to dust, to make a large trade cross many levels. It costs them over ten times what it costs to clear, and a trade stops after 256 levels instead of failing.
- **Your price is public.** A resting order can be filled the moment the market moves past it.
- **Rounding.** See [How it works](protocol.md#rounding).

## If an exploit is under way

Nobody can pause the contract, so recovery depends on whitehats. They may rescue funds and send them to our 2-of-3 Safe,
which is live at the same address on every chain we support. The legal agreement that protects them is **planned but not
adopted yet**. See [Whitehat Safe Harbor](safe-harbor.md).

## Report a problem

Email support@asyncswap.org. Please don't open a public issue for a vulnerability.
