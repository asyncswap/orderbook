// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";

/// @notice Implement this to pay for a fill with the tokens it buys.
interface IFiller {
    /// @notice Called by AsyncSwap after `received` of `output` arrives and before `owed` of `input` is pulled.
    ///         If `input` is ETH, nothing can be pulled: pay with `poolManager.settleFor{value: owed}(msg.sender)`.
    ///         With `Claims`, `received` arrives and `owed` is pulled as PoolManager claims, ETH included.
    ///         Check that `msg.sender` is AsyncSwap. The PoolManager is unlocked, so v4 swaps work here directly.
    function onFill(Currency input, Currency output, uint256 owed, uint256 received, bytes calldata data) external;
}
