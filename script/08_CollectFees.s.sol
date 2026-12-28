// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Sends the fees of one currency to the fee recipient. Anyone can run it. ORDERBOOK is the deployed hook, and CURRENCY
///         is the token, or the zero address for ETH. The dollar token unless set.
contract CollectFees is Step {
    function run() external returns (uint256 amount) {
        Orderbook orders = _orders();
        return collect(orders, Currency.wrap(vm.envOr("CURRENCY", Currency.unwrap(orders.usdc()))));
    }

    function collect(Orderbook orders, Currency currency) public returns (uint256 amount) {
        require(orders.fees(currency) != 0, "no fees to collect");

        vm.broadcast();
        amount = orders.collect(currency);
        console.log("Sent to", orders.feeRecipient());
        _log(currency, amount);
    }
}
