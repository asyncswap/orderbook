// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Places an order that waits for the price to come to it. Settings:
///         ORDERBOOK and TOKEN  the pool, as in 01_CreatePool, with POOL_FEE and TICK_SPACING if it has others
///         SIDE                 buy or sell TOKEN
///         AMOUNT               what you pay: dollars to buy, TOKEN to sell
///         PRICE                dollars per TOKEN. The order goes in the nearest range that is never worse
contract PlaceOrder is Step {
    function run() external returns (uint256 number, uint256 paid) {
        Orderbook orders = _orders();
        PoolKey memory key = _pool(orders);
        bool isBuy = _isBuy();
        Currency token = _token(orders, key);
        uint256 amount = _parse(vm.envString("AMOUNT"), _decimals(isBuy ? orders.usdc() : token));
        return place(orders, key, isBuy, amount, _price(token, orders.usdc()));
    }

    /// @param amount What to pay, in the smallest unit.
    /// @param price In the units of `PRICE_SCALE`: the dollar token's smallest unit per the other's.
    function place(Orderbook orders, PoolKey memory key, bool isBuy, uint256 amount, uint256 price)
        public
        returns (uint256 number, uint256 paid)
    {
        bool zeroForOne = _zeroForOne(orders, key, isBuy);
        int24 tick = _range(orders, key, zeroForOne, price);
        require(!_reached(orders, key, tick, zeroForOne), "the price is already there: use 03_SwapAndPlace");
        Currency input = zeroForOne ? key.currency0 : key.currency1;

        vm.startBroadcast();
        uint256 value = _approve(input, tx.origin, address(orders), amount);
        (number, paid) = orders.place{value: value}(key, tick, zeroForOne, amount);
        vm.stopBroadcast();

        console.log("From tick, to tick", vm.toString(tick), vm.toString(tick + key.tickSpacing));
        console.log("Waiting");
        _log(input, paid);
        console.log("Tick orderbook, unless another opens first:", number);
        console.log("To claim or cancel, set NUMBER to it. OrderPlaced has the final one.");
    }
}
