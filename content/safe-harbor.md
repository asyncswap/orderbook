# Whitehat Safe Harbor

> **Status: not adopted yet.** This page is the plan for adopting the
> [SEAL Whitehat Safe Harbor Agreement](https://frameworks.securityalliance.org/safe-harbor/overview) (V3) at
> mainnet launch. Values marked **TBD** must be decided before adoption.

## What it is

Safe Harbor lets whitehats rescue funds from Async Swap contracts **during an active or imminent exploit**: an
attack in the mempool, or one that has already drained some funds. The whitehat sends the rescued funds to our
recovery address and may keep a capped bounty. They act under a legal agreement we published ahead of time, so
they don't have to wait for permission while funds drain.

It is not a bug bounty. Vulnerabilities found before an exploit go through responsible disclosure. The agreement
never protects whoever started the exploit.

## Scope

| Term | Value |
| --- | --- |
| Agreement version | SEAL Safe Harbor V3 |
| Protocol name | Async Swap |
| Asset recovery address | The Async Swap 2-of-3 Safe `0x0d8531E559B01b15b4415B2fBFdC6C92b25337f7`, only on chains where it is deployed (see below) |
| Security contacts | **TBD**: at least two channels (email and Signal or Telegram), watched during incidents |
| Bounty percentage | **TBD**: 10% recommended, matching the bug bounty's critical payout |
| Bounty cap (per whitehat) | **TBD** USD, matching the bug bounty's maximum payout |
| Aggregate bounty cap | **TBD** (optional). If set, `retainable` must be `false` |
| Retainable | **TBD**: whether a whitehat may deduct the bounty from the rescued funds |
| Identity | **TBD**: anonymous, pseudonymous or KYC |
| Agreement URI | **TBD**: durable link to the exact adopted agreement text |

### Accounts in scope

Chains use CAIP-2 ids. Each chain lists one contract, `Orderbook`: user funds sit in its pool positions and PoolManager claims.
Add a chain once the contract is deployed there.

| Chain | CAIP-2 | Accounts | Child contract scope |
| --- | --- | --- | --- |
| Unichain | `eip155:130` | `Orderbook`, after mainnet deployment | `None` |
| Robinhood Chain | `eip155:4663` | same | `None` |
| Arc | `eip155:5042` | same | `None` |
| Base | `eip155:8453` | same | `None` |
| Base, earlier version | `eip155:8453` | `0x91D5A147C95efee3474B0d89Ff8f9C875463a888`, `0x411d6B5159B3E0F3cDEeD5ee87A607DA38b91357`, `0x4f3EA396DDc3e33fA69Bc3A30706EF8Dd65d36B3` | `None` |

The earlier Base contracts are retired, but anyone can still call them, so they stay covered. They held no ETH, USDC or
WETH on 2026-12-17.

### Recovery address by chain

The address is the same on every chain, but it can only recover funds where the Safe is deployed. Do not add a
chain to the agreement, or send rescued funds there, until `getThreshold()` on that chain returns 2 and
`getOwners()` matches Ethereum.

| Chain | Recovery address | Safe deployed |
| --- | --- | --- |
| Base | `0x0d8531E559B01b15b4415B2fBFdC6C92b25337f7` | Yes, 2 of 3 (checked 2026-12-17) |
| Robinhood Chain | same | Yes, 2 of 3 (checked 2026-12-17) |
| Unichain | same | Yes, 2 of 3 (checked 2026-12-17) |
| Arc | same | Yes, 2 of 3 (checked 2026-12-17) |

When a new contract is deployed, add it with the V3 `addChains` script, or `addOrSetChains` to replace an entry, and read back
the result with `getDetails()`.

### What a rescue looks like

`Orderbook` has no owner, pause or upgrade, so the team can't stop an exploit. A rescue means reaching the funds before
the attacker does, usually with the same bug, and sending them to the recovery Safe. That makes this agreement the main
protection once an exploit has begun.

- **Where the funds are:** waiting orders are liquidity in Uniswap v4 pools, in positions owned by `Orderbook`.
  Filled orders and fees are PoolManager ERC-6909 claims it owns. A claim's id is the token's address as a number, and ETH
  is 0.
- **What to send:** tokens or ETH. The Safe can also receive the claims themselves, which is faster if time is short, but
  it then needs a helper contract to redeem them.
- **What owners can do:** `cancel(orderbook, true)` their orders, which pays in claims, so a token can't refuse to pay them. Nobody can switch that off, and it works for as long as the funds are there, except in the pool of a [hostile token](security.md#known-limits).
- **Afterwards:** what each owner is due can be worked out from the events, `getOrderbook` and `liquidityOf` as of the block before the
  exploit, and the Safe pays it back.

## On-chain registration

The V3 contracts are deployed with CREATE3 at the same address on every chain where V3 is live:

| Contract | Address |
| --- | --- |
| `SafeHarborRegistry` | `0x326733493E143b8904716E7A64A9f4fb6A185a2c` |
| `AgreementFactory` | `0xcf317fE605397bC3fae6DAD06331aE5154F277fF` |
| `ChainValidator` (proxy) | `0xd01C76ccE414d9B0a294abAFD94feD2e0B88675D` |

The registry has code on Base and **none on Unichain, Robinhood Chain or Arc** (checked 2026-12-17). One agreement can
list every chain, so we register it once, on Base. Its scope still covers the other chains.

Steps:

1. Fill [`script/config/safe-harbor.json`](../script/config/safe-harbor.json). It follows SEAL's
   [V3 example](https://github.com/security-alliance/safe-harbor/blob/v3.0/registry-contracts/examples/agreementDetails.json).
   Replace every placeholder and add the new deployments to `chains`.
2. Deploy the agreement without registering it, using SEAL's
   [`AdoptSafeHarbor.s.sol`](https://github.com/security-alliance/safe-harbor/blob/v3.0/registry-contracts/script/AdoptSafeHarbor.s.sol):

   ```bash
   AGREEMENT_DETAILS_PATH=script/config/safe-harbor.json \
   AGREEMENT_OWNER=<safe> \
   AGREEMENT_FACTORY=0xcf317fE605397bC3fae6DAD06331aE5154F277fF \
   CHAIN_VALIDATOR_ADDRESS=0xd01C76ccE414d9B0a294abAFD94feD2e0B88675D \
   ADOPT_TO_REGISTRY=false \
   forge script script/AdoptSafeHarbor.s.sol --rpc-url base --broadcast
   ```

   Run it from a checkout of `security-alliance/safe-harbor` at `v3.0`.
3. Verify the deployed agreement: call `getDetails()` and compare the scope, each recovery address, the contacts
   and the bounty with this page.
4. Register it from the Async Swap Safe: in the Transaction Builder, call
   `SafeHarborRegistry.adoptSafeHarbor(<agreement>)`. The registry records the caller as the adopter, so it must be
   that Safe. Simulate first and check for a `SafeHarborAdoption` event with the Safe as `adopter`.
5. Check `getAgreement(<safe>)` returns the agreement, then fill in its address below.

| Field | Value |
| --- | --- |
| Agreement address | **TBD** |
| Adopter | **TBD** (the Async Swap Safe) |
| Registration transaction | **TBD** |

## Terms of Service and announcement

- Add the user consent clause from Exhibit D of the
  [V3 agreement](https://github.com/security-alliance/safe-harbor/blob/v3.0/documents/agreement.md#the-agreement)
  to the app's Terms of Service, with the adoption date and the agreement link.
- Announce the adoption, link this page, and list Async Swap on the
  [SEAL Safe Harbor dashboard](https://safeharbor.securityalliance.org/).

## For whitehats

If Async Swap is being exploited right now and you can rescue funds, follow SEAL's
[whitehat rescue guide](https://frameworks.securityalliance.org/safe-harbor/whitehat). Send rescued funds only to
the recovery address for that chain, listed in the registered agreement. Notify our security contacts as the
agreement requires. To report a vulnerability that is not being exploited, use responsible disclosure instead.
