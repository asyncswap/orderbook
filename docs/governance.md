# Governance token (ASWAP)

ASWAP is the Async Swap governance token. It has one address on every chain it lives on, a fixed supply of
1,000,000,000, and voting and permits built in. Manage it at
[governance.asyncswap.org](https://governance.asyncswap.org): see supply on each chain, bridge ASWAP, track
withdrawals and delegate votes.

## Address

`0xaaaA3A4Ec6e57C79a5ac5174d907Ab0D844fAAaA`

| Chain | Chain id | Explorer |
| --- | --- | --- |
| Base | 8453 | [basescan.org](https://basescan.org/token/0xaaaA3A4Ec6e57C79a5ac5174d907Ab0D844fAAaA) |
| Ethereum | 1 | [etherscan.io](https://etherscan.io/token/0xaaaA3A4Ec6e57C79a5ac5174d907Ab0D844fAAaA) |
| Optimism | 10 | [optimistic.etherscan.io](https://optimistic.etherscan.io/token/0xaaaA3A4Ec6e57C79a5ac5174d907Ab0D844fAAaA) |
| Unichain | 130 | [uniscan.xyz](https://uniscan.xyz/token/0xaaaA3A4Ec6e57C79a5ac5174d907Ab0D844fAAaA) |

| Field | Value |
| --- | --- |
| Name | Async Swap |
| Symbol | ASWAP |
| Decimals | 18 |
| Total supply | 1,000,000,000 ASWAP, across all chains |
| Contract | `AsyncSwapGovernance` |

The token was deployed with CREATE2, using the same bytecode, constructor argument and salt on each chain, so the
address is identical everywhere. Use only this address: any other contract calling itself ASWAP is not the
token.

## Supply

The full 1B was minted once, on Ethereum, at deployment. No one can mint more. Bridging burns ASWAP on the chain it
leaves and mints the same amount on the chain it arrives at, so nothing is escrowed. The total across the four
chains is always 1B. While a transfer is in flight, it has been burned on the source chain and not yet minted on
the destination, so the per-chain totals can add up to less than 1B for that time.

## Bridging

Each OP Stack standard bridge pairs ASWAP with itself (`remoteToken()` returns the token's own address), and
Ethereum is the hub:

```mermaid
flowchart LR
    B[Base] -- "~7 days: prove, then finalize" --> E[Ethereum]
    O[Optimism] -- "~7 days" --> E
    U[Unichain] -- "~7 days" --> E
    E -- minutes --> B
    E -- minutes --> O
    E -- minutes --> U
```

- **Into Ethereum** takes about 7 days. Prove the withdrawal once the L2 has posted its output root (about an
  hour), then finalize it after the challenge window.
- **Out of Ethereum** to Base, Optimism or Unichain takes minutes.
- To move between two L2s, go through Ethereum.

The governance app runs all of these steps, including prove and finalize.

**Who can mint and burn:**

- On Base, Optimism and Unichain: that chain's L2StandardBridge (`0x4200000000000000000000000000000000000010`).
- On Ethereum: the L1StandardBridge of Base, Optimism and Unichain. Each one burns on a deposit to its chain and
  mints only when it finalizes a withdrawal from its own chain, where the tokens were already burned.
- On any other chain: no one.

## Voting

ASWAP implements `ERC20Votes`. Voting power comes from delegation, not from holding: a balance counts only after
its holder delegates, either to someone else or to themselves. Delegate in the governance app, by calling
`delegate(delegatee)`, or without gas with a signed `delegateBySig`.

- The votes clock is the block timestamp (`CLOCK_MODE()` returns `mode=timestamp`), so past voting power is read
  by time: `getPastVotes(account, timepoint)` and `getPastTotalSupply(timepoint)`.
- Votes are tracked separately on each chain, and count only the ASWAP held on that chain. Bridging moves the
  balance, and the voting power with it once the receiver has delegated on the destination chain.
- No governor contract is deployed yet. The token records voting power for one to use.

Votes are counted on [Snapshot](https://snapshot.box/#/s:asyncswap.eth) with the `erc20-votes` strategy on
Ethereum.

## Permits

**Permit (ERC-2612):** approve with a signature instead of a transaction. The EIP-712 domain name is
`Async Swap`.

## Migration from the previous token

The previous ASWAP (`0xAAAa13D374d9df074C027d313f317917424dAaAA`) is retired. Holders at the snapshot migrate 1:1 on the Migrate tab of
[governance.asyncswap.org](https://governance.asyncswap.org/app#migrate). Old ASWAP is sent to `0x…dEaD`.

| Chain | Migrator | Pays |
| --- | --- | --- |
| Ethereum | `0xfc7652ec1b1915523958D7eDe8f4fa40df47dB37` | new ASWAP in the same transaction |
| Base | `0x2BFe49ad1e0cc231e125c98B5E8922b6D08121B7` | new ASWAP on Ethereum, from the treasury Safe |

Each wallet can migrate up to its snapshot balance, checked against a Merkle root. Old ASWAP acquired after the
snapshot cannot be migrated.

## Ownership

The supply and both migrators are held by the Async Swap 2-of-3 Safe
`0x0d8531E559B01b15b4415B2fBFdC6C92b25337f7`.

## Security

Report security issues with the token to support@asyncswap.org.
