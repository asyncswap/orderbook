# Deployments

**The order book described in these docs is not deployed yet**, on any network. It is unaudited.

## Testnets: the previous version

The testnets still run the previous version, v2, which has a different interface. Its guides are in its own repository at [`5581f64e`](https://github.com/asyncswap/contracts/tree/5581f64e/docs).

|  | Unichain Sepolia (1301) | Robinhood Chain testnet (46630) |
| --- | --- | --- |
| `AsyncSwap` (hook) | [`0x91eDACFbb7E22C0cCeF2135D0B4e728Fc6766888`](https://sepolia.uniscan.xyz/address/0x91eDACFbb7E22C0cCeF2135D0B4e728Fc6766888) | [`0x9158D9E04826c4944A16a4d7BC84DB3659ac6888`](https://explorer.testnet.chain.robinhood.com/address/0x9158D9E04826c4944A16a4d7BC84DB3659ac6888) |
| `Router` | [`0x35a1315939ECAa78331a42142e654dDD70017773`](https://sepolia.uniscan.xyz/address/0x35a1315939ECAa78331a42142e654dDD70017773) | [`0xCaDee922ab8562bC389a60c1454bF776c91E8773`](https://explorer.testnet.chain.robinhood.com/address/0xCaDee922ab8562bC389a60c1454bF776c91E8773) |
| PoolManager | [`0x00B036B58a818B1BC34d502D3fE730Db729e62AC`](https://sepolia.uniscan.xyz/address/0x00B036B58a818B1BC34d502D3fE730Db729e62AC) | [`0x8366a39CC670B4001A1121B8F6A443A643e40951`](https://explorer.testnet.chain.robinhood.com/address/0x8366a39CC670B4001A1121B8F6A443A643e40951) |

Every address, with its transaction and start block, is in [`deployments/`](https://github.com/asyncswap/contracts/tree/main/deployments) of the v2 repository, asyncswap/contracts.

Orders belong to the contract they were placed in. They will not move to the new one: cancel or claim them through the old Router.

## Faucets

| Network | Faucet |
| --- | --- |
| Unichain Sepolia | ETH from the faucets in the [Unichain docs](https://docs.unichain.org/docs/tools/faucets); USDC from [Circle](https://faucet.circle.com/) |
| Robinhood Chain testnet | ETH from [faucet.testnet.chain.robinhood.com](https://faucet.testnet.chain.robinhood.com/); USDG from [faucet.paxos.com](https://faucet.paxos.com) |
