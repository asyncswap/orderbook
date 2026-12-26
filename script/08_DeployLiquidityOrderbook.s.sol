// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {LiquidityOrderbook} from "src/LiquidityOrderbook.sol";
import {Chains} from "./Chains.sol";
import {Step, console} from "./Step.sol";

/// @notice Deploys LiquidityOrderbook, a prototype, at an address whose low bits carry its hook permissions.
///         MINIMUM is the least an order can be worth, in whole USDC: 10 unless set. The PoolManager and USDC come from
///         `Chains.sol`. Set POOL_MANAGER or USDC to use others, or for a chain that isn't there. On Arc, USDC as the zero
///         address is its native form. All three are fixed forever.
contract DeployLiquidityOrderbook is Step {
    function run() external returns (LiquidityOrderbook) {
        Chains.Chain memory chain = Chains.get(block.chainid);
        address manager = vm.envOr("POOL_MANAGER", chain.poolManager);
        // Not from the default, because the zero address is a valid choice.
        bool ownUsdc = vm.envExists("USDC");
        require(ownUsdc || chain.usdc != address(0), "this chain isn't in Chains.sol: set POOL_MANAGER and USDC");
        address usdc = ownUsdc ? vm.envAddress("USDC") : chain.usdc;
        return deploy(manager, usdc, ownUsdc ? "" : chain.symbol, vm.envOr("MINIMUM", string("10")));
    }

    /// @param symbol What the token must call itself, or empty for anything.
    function deploy(address manager, address usdc, string memory symbol, string memory wholeMinimum)
        public
        returns (LiquidityOrderbook orders)
    {
        require(manager.code.length != 0, "no PoolManager here");
        // Ether is the native token everywhere else, and it isn't worth a dollar.
        require(usdc != address(0) || block.chainid == 5042, "USDC is native only on Arc");
        require(usdc == address(0) || usdc.code.length != 0, "no USDC here");
        string memory found = usdc == address(0) ? "native USDC" : IERC20Metadata(usdc).symbol();
        require(
            bytes(symbol).length == 0 || keccak256(bytes(found)) == keccak256(bytes(symbol)), "not the dollar token"
        );
        uint8 decimals = _decimals(Currency.wrap(usdc));
        require(bytes(symbol).length == 0 || decimals == 6, "expected 6 decimals");
        uint256 minimum = _parse(wholeMinimum, decimals);
        require(minimum != 0, "MINIMUM must be more than zero");

        bytes memory initCode =
            abi.encodePacked(type(LiquidityOrderbook).creationCode, abi.encode(manager, usdc, minimum));
        bytes32 hash = keccak256(initCode);
        uint160 flags = Hooks.BEFORE_INITIALIZE_FLAG | Hooks.AFTER_SWAP_FLAG;
        uint256 salt;
        address at;
        do {
            at = vm.computeCreate2Address(bytes32(++salt), hash, CREATE2_FACTORY);
        } while (uint160(at) & Hooks.ALL_HOOK_MASK != flags || at.code.length != 0);

        vm.broadcast();
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(bytes32(salt), initCode));
        require(ok && at.code.length != 0, "deployment failed");
        orders = LiquidityOrderbook(at);
        require(
            address(orders.poolManager()) == manager && Currency.unwrap(orders.usdc()) == usdc
                && orders.minimum() == minimum,
            "wrong settings"
        );
        console.log("PoolManager", manager);
        console.log("Dollar token", found, usdc);
        console.log("Minimum", wholeMinimum, minimum);
        console.log("LiquidityOrderbook", at);
    }
}
