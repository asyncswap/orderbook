// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Book} from "src/Book.sol";
import {LiquidityOrderbook} from "src/LiquidityOrderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Creates a pool of TOKEN and the dollar token that uses LiquidityOrderbook. Settings:
///         LIQUIDITY_ORDERBOOK  the deployed hook
///         TOKEN                the other token. The zero address is ETH
///         PRICE                dollars per TOKEN, like 3000. It must be the market price, or the first swaps profit from it
///         POOL_FEE and TICK_SPACING are optional: 500 (0.05%) and 10. Adds no liquidity.
contract CreateLiquidityPool is Step {
    function run() external returns (PoolKey memory key) {
        LiquidityOrderbook orders = LiquidityOrderbook(vm.envAddress("LIQUIDITY_ORDERBOOK"));
        uint24 fee = uint24(vm.envOr("POOL_FEE", uint256(500)));
        int24 spacing = int24(int256(vm.envOr("TICK_SPACING", uint256(10))));
        Currency token = Currency.wrap(vm.envAddress("TOKEN"));
        return create(orders, token, _price(token, orders.usdc()), fee, spacing);
    }

    /// @param price In the units of `Book.PRICE_SCALE`: the dollar token's smallest unit per `token`'s.
    function create(LiquidityOrderbook orders, Currency token, uint256 price, uint24 fee, int24 spacing)
        public
        returns (PoolKey memory key)
    {
        Currency usdc = orders.usdc();
        require(!(token == usdc), "TOKEN is the dollar token");
        bool first = token < usdc;
        key = PoolKey(first ? token : usdc, first ? usdc : token, fee, spacing, IHooks(address(orders)));
        uint256 ratio =
            first ? Math.mulDiv(price, 1 << 192, Book.PRICE_SCALE) : Math.mulDiv(Book.PRICE_SCALE, 1 << 192, price);

        IPoolManager manager = orders.poolManager();

        vm.broadcast();
        int24 tick = manager.initialize(key, uint160(Math.sqrt(ratio)));
        console.log("Pool", vm.toString(keccak256(abi.encode(key))));
        console.log("Tick", tick);
    }
}
