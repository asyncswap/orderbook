// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/// @notice What `LiquidityOrderbook` is deployed with on each chain: Uniswap's PoolManager and the main dollar token.
///
///         USDC addresses are from https://developers.circle.com/stablecoins/usdc-contract-addresses. Robinhood Chain has
///         no USDC from Circle, so it uses USDG, from Paxos. PoolManagers are from
///         https://developers.uniswap.org/contracts/v4/deployments. Both can never change once deployed, so the deploy
///         script also reads the token's symbol and decimals from the chain and compares them.
library Chains {
    struct Chain {
        address poolManager;
        address usdc;
        string symbol;
    }

    function get(uint256 chainId) internal pure returns (Chain memory) {
        // Unichain
        if (chainId == 130) {
            return Chain(0x1F98400000000000000000000000000000000004, 0x078D782b760474a361dDA0AF3839290b0EF57AD6, "USDC");
        }
        // Robinhood Chain
        if (chainId == 4663) {
            return Chain(0x8366a39CC670B4001A1121B8F6A443A643e40951, 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168, "USDG");
        }
        // Arc. USDC is also its native token. This is the ERC-20 form, with 6 decimals. For pools of the native form, with
        // 18, deploy with USDC set to the zero address.
        if (chainId == 5042) {
            return Chain(0x8366a39CC670B4001A1121B8F6A443A643e40951, 0x3600000000000000000000000000000000000000, "USDC");
        }
        // Base
        if (chainId == 8453) {
            return Chain(0x498581fF718922c3f8e6A244956aF099B2652b2b, 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913, "USDC");
        }
        // Unichain Sepolia
        if (chainId == 1301) {
            return Chain(0x00B036B58a818B1BC34d502D3fE730Db729e62AC, 0x31d0220469e10c4E71834a79b1f276d740d3768F, "USDC");
        }
        // Robinhood Chain testnet
        if (chainId == 46630) {
            return Chain(0x8366a39CC670B4001A1121B8F6A443A643e40951, 0x7E955252E15c84f5768B83c41a71F9eba181802F, "USDG");
        }
        return Chain(address(0), address(0), "");
    }
}
