// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Chains} from "./Chains.sol";
import {Step, console} from "./Step.sol";

/// @notice Deploys Orderbook, a prototype, at an address whose low bits carry its hook permissions.
///         MINIMUM is the least an order can be worth, in whole USDC: 10 unless set. The PoolManager and USDC come from
///         `Chains.sol`. Set POOL_MANAGER or USDC to use others, or for a chain that isn't there. On Arc, USDC as the zero
///         address is its native form. The 0.02% fee goes to the Async Swap Safe. Set FEE_RECIPIENT to use another address,
///         which testnets need, because the Safe isn't there. All four are fixed forever.
contract DeployOrderbook is Step {
    address constant SAFE = 0x0d8531E559B01b15b4415B2fBFdC6C92b25337f7;

    function run() external returns (Orderbook) {
        Chains.Chain memory chain = Chains.get(block.chainid);
        address manager = vm.envOr("POOL_MANAGER", chain.poolManager);
        // Not from the default, because the zero address is a valid choice.
        bool ownUsdc = vm.envExists("USDC");
        require(ownUsdc || chain.usdc != address(0), "this chain isn't in Chains.sol: set POOL_MANAGER and USDC");
        address usdc = ownUsdc ? vm.envAddress("USDC") : chain.usdc;
        address recipient = vm.envOr("FEE_RECIPIENT", SAFE);
        require(recipient != SAFE || SAFE.code.length != 0, "the Safe isn't on this chain: set FEE_RECIPIENT");
        return deploy(manager, usdc, ownUsdc ? "" : chain.symbol, vm.envOr("MINIMUM", string("10")), recipient);
    }

    /// @param symbol What the token must call itself, or empty for anything.
    function deploy(
        address manager,
        address usdc,
        string memory symbol,
        string memory wholeMinimum,
        address feeRecipient
    ) public returns (Orderbook orders) {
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

        orders = Orderbook(
            _create2(abi.encodePacked(type(Orderbook).creationCode, abi.encode(manager, usdc, minimum, feeRecipient)))
        );
        require(
            address(orders.poolManager()) == manager && Currency.unwrap(orders.usdc()) == usdc
                && orders.minimum() == minimum && orders.feeRecipient() == feeRecipient,
            "wrong settings"
        );
        console.log("PoolManager", manager);
        console.log("Dollar token", found, usdc);
        console.log("Minimum", wholeMinimum, minimum);
        console.log("Fee recipient", feeRecipient);
        console.log("Orderbook", address(orders));
    }

    /// @dev Tries salts until the address has the hook's permissions.
    function _create2(bytes memory initCode) private returns (address at) {
        bytes32 hash = keccak256(initCode);
        uint160 flags =
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_DONATE_FLAG;
        uint256 salt;
        do {
            at = vm.computeCreate2Address(bytes32(++salt), hash, CREATE2_FACTORY);
        } while (uint160(at) & Hooks.ALL_HOOK_MASK != flags || at.code.length != 0);

        vm.broadcast();
        (bool ok,) = CREATE2_FACTORY.call(abi.encodePacked(bytes32(salt), initCode));
        require(ok && at.code.length != 0, "deployment failed");
    }
}
