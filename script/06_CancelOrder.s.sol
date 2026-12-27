// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Takes out all of your order, whatever its state, with its fees. Without --broadcast it shows what you would get.
///         ORDERBOOK  the deployed hook
///         NUMBER     the tick orderbook the order is in, from when it was placed
///         AS_CLAIMS  true to be paid in PoolManager claims, which always arrive, even if a token refuses to pay you
contract CancelOrder is Step {
    function run() external returns (uint256 amount0, uint256 amount1) {
        return cancel(_orders(), vm.envUint("NUMBER"), vm.envOr("AS_CLAIMS", false));
    }

    function cancel(Orderbook orders, uint256 number, bool asClaims) public returns (uint256 amount0, uint256 amount1) {
        require(orders.liquidityOf(number, tx.origin) != 0, "you have no order here: check NUMBER");

        vm.broadcast();
        (amount0, amount1) = orders.cancel(number, asClaims);
        console.log(asClaims ? "Returned as claims" : "Returned");
        _logAmounts(orders.getOrderbook(number).key, amount0, amount1);
    }
}
