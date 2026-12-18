// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncSwap, Order} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

/// @notice Pays an order's owner for what has sold. Anyone can run it. Uses ORDER_BLOCK and, if needed, ORDER_ID.
contract ClaimOrder is Step {
    function run() external {
        AsyncSwap swap = _swap();
        Order memory order = _order(swap);
        (uint256 left, uint256 claimable) = swap.status(order);
        console.log("Pays the owner", claimable);
        console.log("Left waiting  ", left);
        require(claimable != 0, "nothing to claim yet");

        vm.broadcast();
        swap.claim(order);
    }
}
