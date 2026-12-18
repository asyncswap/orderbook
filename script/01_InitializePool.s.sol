// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {AsyncSwap} from "src/AsyncSwap.sol";
import {Book} from "src/Book.sol";
import {Step, console} from "./Step.sol";

/// @notice Creates the Uniswap pool that swaps can place orders through (step 03). The order book itself needs no
///         setup. Uses BASE, QUOTE, PRICE, and optionally POOL_FEE and TICK_SPACING. Adds no liquidity.
contract InitializePool is Step {
    function run() external {
        AsyncSwap swap = _swap();
        (Currency base, Currency quote) = _tokens();
        PoolKey memory key = _poolKey(swap, base, quote);
        uint256 price = _price(base, quote);
        uint256 ratio = key.currency0 == base
            ? Math.mulDiv(price, 1 << 192, Book.PRICE_SCALE)
            : Math.mulDiv(Book.PRICE_SCALE, 1 << 192, price);

        IPoolManager manager = swap.poolManager();

        vm.broadcast();
        int24 tick = manager.initialize(key, uint160(Math.sqrt(ratio)));
        console.log("Pool", vm.toString(keccak256(abi.encode(key))));
        console.log("Tick", tick);
    }
}
