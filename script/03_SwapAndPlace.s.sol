// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Trades at once down to PRICE, before the pool's fee, and leaves the rest waiting there. Same settings as
///         02_PlaceOrder. If the price hasn't reached the range yet, it does what that does.
contract SwapAndPlace is Step {
    function run() external returns (uint256 number, uint256 paid, uint256 received) {
        Orderbook orders = _orders();
        PoolKey memory key = _pool(orders);
        bool isBuy = _isBuy();
        Currency token = _token(orders, key);
        uint256 amount = _parse(vm.envString("AMOUNT"), _decimals(isBuy ? orders.usdc() : token));
        return swapAndPlace(orders, key, isBuy, amount, _price(token, orders.usdc()));
    }

    /// @param amount What to pay, in the smallest unit.
    /// @param price In the units of `PRICE_SCALE`: the dollar token's smallest unit per the other's.
    function swapAndPlace(Orderbook orders, PoolKey memory key, bool isBuy, uint256 amount, uint256 price)
        public
        returns (uint256 number, uint256 paid, uint256 received)
    {
        bool zeroForOne = _zeroForOne(orders, key, isBuy);
        int24 tick = _range(orders, key, zeroForOne, price);
        _reached(orders, key, tick, zeroForOne); // checks that the pool exists
        Currency input = zeroForOne ? key.currency0 : key.currency1;

        vm.startBroadcast();
        uint256 value = _approve(input, tx.origin, address(orders), amount);
        (number, paid, received) = orders.swapAndPlace{value: value}(key, tick, zeroForOne, amount);
        vm.stopBroadcast();

        console.log("From tick, to tick", vm.toString(tick), vm.toString(tick + key.tickSpacing));
        console.log("Paid, for both the swap and the order");
        _log(input, paid);
        console.log("Received at once");
        _log(zeroForOne ? key.currency1 : key.currency0, received);
        if (number == 0) {
            console.log("Nothing is left waiting.");
            return (number, paid, received);
        }
        console.log("Tick orderbook, unless another opens first:", number);
        console.log("To claim or cancel, set NUMBER to it. OrderPlaced has the final one.");
    }
}
