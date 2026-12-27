// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

/// @notice Pays the owner of a filled order, with its fees. Anyone can run it. Settings:
///         ORDERBOOK  the deployed hook
///         NUMBER     the tick orderbook the order is in, from when it was placed
///         OWNER      whose order it is: you, unless set
contract ClaimOrder is Step {
    function run() external returns (uint256 amount0, uint256 amount1) {
        return claim(_orders(), vm.envUint("NUMBER"), vm.envOr("OWNER", msg.sender));
    }

    function claim(Orderbook orders, uint256 number, address owner) public returns (uint256 amount0, uint256 amount1) {
        require(orders.liquidityOf(number, owner) != 0, "no order here: check NUMBER and OWNER");
        require(orders.getOrderbook(number).filled, "not filled yet: 06_CancelOrder takes it out as it is");

        vm.broadcast();
        (amount0, amount1) = orders.claim(number, owner);
        console.log("Paid to", owner);
        _logAmounts(orders.getOrderbook(number).key, amount0, amount1);
    }
}
