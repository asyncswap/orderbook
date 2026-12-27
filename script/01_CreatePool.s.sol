// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Creates a pool of TOKEN and the dollar token that uses Orderbook. Settings:
///         ORDERBOOK            the deployed hook
///         TOKEN                the other token. The zero address is ETH
///         PRICE                dollars per TOKEN, like 3000. It must be the market price, or the first swaps profit from it
///         POOL_FEE and TICK_SPACING are optional: 500 (0.05%) and 10. Adds no liquidity.
contract CreateLiquidityPool is Step {
    function run() external returns (PoolKey memory key) {
        Orderbook orders = _orders();
        key = _pool(orders);
        Currency token = _token(orders, key);
        return create(orders, token, _price(token, orders.usdc()), key.fee, key.tickSpacing);
    }

    /// @param price In the units of `PRICE_SCALE`: the dollar token's smallest unit per `token`'s.
    function create(Orderbook orders, Currency token, uint256 price, uint24 fee, int24 spacing)
        public
        returns (PoolKey memory key)
    {
        key = _pool(orders, token, fee, spacing);
        uint160 root = _sqrtPrice(orders, key, price);
        IPoolManager manager = orders.poolManager();

        vm.broadcast();
        int24 tick = manager.initialize(key, root);
        console.log("Pool", vm.toString(keccak256(abi.encode(key))));
        console.log("Tick", tick);
    }
}
