# Mainnet readiness

**Blocked: not audited.** Scope: [`audit/AUDIT_SCOPE.md`](audit/AUDIT_SCOPE.md).

- [ ] Freeze the commit and complete an independent audit. Fix or acknowledge every finding, with a test for each fix.
- [ ] Support the new contract in the indexer, API and app, including claiming for makers.
- [ ] Deploy to the testnets and run every script in `script/` there.
- [ ] Run a keeper that calls `clear` when crossed ranges are left. Past 16, swaps back through them wait for it.
- [ ] Have liquidity ready for each pool on day one. New pools start empty.
- [ ] Confirm the values that can never change: the PoolManager, the dollar token (USDC, or USDG on Robinhood Chain)
      the minimum order in it ($10 unless changed) and the fee recipient (the Async Swap Safe).
- [ ] Adopt Safe Harbor **before** accepting deposits, because nobody can pause the contract: decide the open terms, then
      register it ([`content/safe-harbor.md`](content/safe-harbor.md)). Add each address as soon as it is deployed.
- [ ] Deploy to mainnet, verify the source, and check `poolManager()`, `usdc()`, `minimum()` and `feeRecipient()` on chain.

| | PoolManager |
| --- | --- |
| Unichain (130) | `0x1F98400000000000000000000000000000000004` |
| Robinhood Chain (4663) | `0x8366a39CC670B4001A1121B8F6A443A643e40951` |
| Arc (5042) | `0x8366a39CC670B4001A1121B8F6A443A643e40951` |
| Base (8453) | `0x498581fF718922c3f8e6A244956aF099B2652b2b` |
