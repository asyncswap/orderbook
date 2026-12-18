// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {AsyncSwap, Claims, Order} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

/// @notice Places an order: trades with whatever is in the book at PRICE or better, and leaves the rest waiting.
contract PlaceOrder is Step {
    function run() external returns (Order memory order) {
        AsyncSwap swap = _swap();
        (Currency base, Currency quote) = _tokens();
        Currency input = _isBuy() ? quote : base;
        uint256 amount = _amount(input);
        Claims claims = _claims();

        vm.startBroadcast();
        uint256 value = _approvePayment(swap, input, amount, claims);
        uint256 received;
        uint256 returned;
        (order, received, returned) =
            swap.place{value: value}(base, quote, _isBuy(), amount, _price(base, quote), claims);
        vm.stopBroadcast();

        console.log("Received at once", received);
        console.log("Left waiting    ", order.amount);
        // Too small to wait, or the book has more prices to go through: run it again to continue.
        if (returned != 0) console.log("Not used        ", returned);
        if (order.amount == 0) return order;
        // Another order landing first changes the id. The block number is always right.
        console.log("Order id, if nothing lands first:", vm.toString(swap.orderId(order)));
        console.log("To claim or cancel it, set ORDER_BLOCK to the block printed below.");
    }
}
