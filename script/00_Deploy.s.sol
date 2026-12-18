// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {AsyncSwap, Minimum} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

/// @notice Deploys AsyncSwap at an address whose low bits carry its hook permissions.
///         POOL_MANAGER and FEE_RECIPIENT are required. So are MINIMUM_TOKENS and MINIMUM_AMOUNTS, two lists of the same
///         length: the least of each token an order may wait with or for, in whole tokens, like "1" for USDC. Set them to
///         empty to have none. All four are fixed forever.
contract Deploy is Step {
    function run() external returns (AsyncSwap swap) {
        address manager = vm.envAddress("POOL_MANAGER");
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        require(manager.code.length != 0, "no PoolManager here");
        require(feeRecipient.code.length != 0, "fee recipient should be the Safe, deployed on this chain");

        Minimum[] memory minimums = _minimums();
        bytes memory initCode =
            abi.encodePacked(type(AsyncSwap).creationCode, abi.encode(manager, feeRecipient, minimums));
        bytes32 hash = keccak256(initCode);
        uint160 flags = Hooks.BEFORE_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG;
        uint256 salt;
        address at;
        do {
            at = vm.computeCreate2Address(bytes32(++salt), hash, CREATE2_FACTORY);
        } while (uint160(at) & Hooks.ALL_HOOK_MASK != flags || at.code.length != 0);

        vm.broadcast();
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(bytes32(salt), initCode));
        require(ok && at.code.length != 0, "deployment failed");
        swap = AsyncSwap(at);
        require(address(swap.poolManager()) == manager && swap.feeRecipient() == feeRecipient, "wrong settings");
        for (uint256 i; i < minimums.length; ++i) {
            require(swap.minimum(minimums[i].currency) == minimums[i].amount, "wrong minimum");
            console.log("Minimum", Currency.unwrap(minimums[i].currency), minimums[i].amount);
        }
        console.log("AsyncSwap", at);
    }

    function _minimums() private view returns (Minimum[] memory minimums) {
        if (bytes(vm.envString("MINIMUM_TOKENS")).length == 0) return minimums;
        address[] memory tokens = vm.envAddress("MINIMUM_TOKENS", ",");
        string[] memory amounts = vm.envString("MINIMUM_AMOUNTS", ",");
        require(tokens.length == amounts.length, "MINIMUM_TOKENS and MINIMUM_AMOUNTS differ in length");
        minimums = new Minimum[](tokens.length);
        for (uint256 i; i < tokens.length; ++i) {
            Currency token = Currency.wrap(tokens[i]);
            minimums[i] = Minimum(token, _parse(amounts[i], _decimals(token)));
        }
    }
}
