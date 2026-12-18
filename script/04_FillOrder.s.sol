// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {AsyncSwap, Claims} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

/// @notice Trades with the orders waiting in the book, best price first, paying up to AMOUNT at PRICE or better.
///         SIDE is your side: buy to fill sell orders.
contract FillOrder is Step {
    function run() external returns (uint256 paid, uint256 received) {
        AsyncSwap swap = _swap();
        (Currency base, Currency quote) = _tokens();
        bool isBuy = _isBuy();
        Currency input = isBuy ? quote : base;
        uint256 amount = _amount(input);
        Claims claims = _claims();

        vm.startBroadcast();
        uint256 value = _approvePayment(swap, input, amount, claims);
        (paid, received) = swap.fill{value: value}(base, quote, isBuy, amount, _price(base, quote), claims, "");
        vm.stopBroadcast();

        require(paid != 0, "nothing in the book at PRICE or better");
        console.log("Paid    ", paid);
        console.log("Received", received);
    }
}
