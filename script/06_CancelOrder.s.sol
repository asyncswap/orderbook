// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AsyncSwap, Claims, Order} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

/// @notice Returns what has not sold and pays out what has. Owner only. Uses ORDER_BLOCK and, if needed, ORDER_ID.
///         With CLAIMS=receive it pays in PoolManager claims, which always arrive, even if a token has blocked you.
contract CancelOrder is Step {
    function run() external {
        AsyncSwap swap = _swap();
        Order memory order = _order(swap);
        Claims claims = _claims();
        (uint256 left, uint256 claimable) = swap.status(order);
        console.log("Returns", left);
        console.log("Pays   ", claimable);

        vm.broadcast();
        swap.cancel(order, claims == Claims.Receive || claims == Claims.Both);
    }
}
