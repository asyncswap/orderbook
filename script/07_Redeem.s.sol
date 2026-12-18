// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {AsyncSwap} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

/// @notice Turns PoolManager claims into the token or ETH they stand for. Uses ASYNC_SWAP, TOKEN and AMOUNT. Without
///         AMOUNT it redeems everything.
contract Redeem is Step {
    function run() external {
        AsyncSwap swap = _swap();
        Currency token = Currency.wrap(vm.envAddress("TOKEN"));
        uint256 held = swap.poolManager().balanceOf(msg.sender, token.toId());
        uint256 amount = bytes(vm.envOr("AMOUNT", string(""))).length == 0 ? held : _amount(token);
        console.log("Claims held", held);
        console.log("Redeems    ", amount);
        require(amount != 0 && amount <= held, "not enough claims");

        vm.startBroadcast();
        _approveClaims(swap, token, amount);
        swap.redeem(token, amount);
        vm.stopBroadcast();
    }
}
