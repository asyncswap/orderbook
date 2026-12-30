// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Fills the ranges the price has passed that no swap has cleared yet, because one swap clears 8 at most. Swaps
///         back towards them revert with ClearFirst while too many are left. Anyone can run it. ORDERBOOK and TOKEN say which pool, as in 01_CreatePool. RANGES is the most to clear: 50 unless set.
contract Clear is Step {
    function run() external returns (uint256 cleared) {
        Orderbook orders = _orders();
        return clear(orders, _pool(orders), vm.envOr("RANGES", uint256(50)));
    }

    function clear(Orderbook orders, PoolKey memory key, uint256 ranges) public returns (uint256 cleared) {
        _reached(orders, key, 0, true); // checks that the pool exists

        vm.broadcast();
        cleared = orders.clear(key, ranges);
        console.log("Ranges cleared", cleared);
    }
}
