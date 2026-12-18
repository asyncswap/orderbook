// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Script, console} from "forge-std/Script.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {AsyncSwap, Claims, Order} from "src/AsyncSwap.sol";
import {Book} from "src/Book.sol";

/// @notice What the numbered scripts share. They read their settings from the environment:
///
///         ASYNC_SWAP  the deployed contract
///         BASE        the token being priced, for example the stock. The zero address is ETH
///         QUOTE       the token it is priced in, for example USDC
///         SIDE        buy or sell, of BASE
///         AMOUNT      what you pay in whole tokens: QUOTE for a buy, BASE for a sell
///         PRICE       QUOTE per BASE in whole tokens, like 250 or 1234.56
///         CLAIMS      none (the default), pay, receive or both: what moves as PoolManager claims instead of tokens
abstract contract Step is Script {
    function _swap() internal view returns (AsyncSwap) {
        return AsyncSwap(vm.envAddress("ASYNC_SWAP"));
    }

    function _tokens() internal view returns (Currency base, Currency quote) {
        base = Currency.wrap(vm.envAddress("BASE"));
        quote = Currency.wrap(vm.envAddress("QUOTE"));
    }

    function _isBuy() internal view returns (bool isBuy) {
        bytes32 side = keccak256(bytes(vm.envString("SIDE")));
        isBuy = side == keccak256("buy");
        require(isBuy || side == keccak256("sell"), "SIDE must be buy or sell");
    }

    function _claims() internal view returns (Claims) {
        bytes32 claims = keccak256(bytes(vm.envOr("CLAIMS", string("none"))));
        if (claims == keccak256("pay")) return Claims.Pay;
        if (claims == keccak256("receive")) return Claims.Receive;
        if (claims == keccak256("both")) return Claims.Both;
        require(claims == keccak256("none"), "CLAIMS must be none, pay, receive or both");
        return Claims.None;
    }

    /// @dev PRICE in the contract's units.
    function _price(Currency base, Currency quote) internal view returns (uint256) {
        uint256 whole = _parse(vm.envString("PRICE"), 18);
        return whole * (Book.PRICE_SCALE / 1e18) * 10 ** _decimals(quote) / 10 ** _decimals(base);
    }

    function _amount(Currency input) internal view returns (uint256) {
        return _parse(vm.envString("AMOUNT"), _decimals(input));
    }

    /// @dev A decimal number like "1234.56", times 10 ** `decimals`.
    function _parse(string memory number, uint8 decimals) internal pure returns (uint256 value) {
        string[] memory parts = vm.split(number, ".");
        require(parts.length <= 2, "not a number");
        value = vm.parseUint(parts[0]) * 10 ** decimals;
        if (parts.length == 2) {
            uint256 digits = bytes(parts[1]).length;
            require(digits <= decimals, "too many decimals");
            value += vm.parseUint(parts[1]) * 10 ** (decimals - digits);
        }
    }

    function _decimals(Currency token) internal view returns (uint8) {
        return token.isAddressZero() ? 18 : IERC20Metadata(Currency.unwrap(token)).decimals();
    }

    /// @dev Approves exactly `amount`, and only if needed. Returns the ETH to send with the call instead, if it is ETH.
    function _approve(Currency token, address spender, uint256 amount) internal returns (uint256 value) {
        if (token.isAddressZero()) return amount;
        IERC20Metadata erc20 = IERC20Metadata(Currency.unwrap(token));
        if (erc20.allowance(msg.sender, spender) < amount) SafeERC20.forceApprove(erc20, spender, amount);
    }

    /// @dev Lets AsyncSwap take the payment, in tokens or in claims. Returns the ETH to send with the call.
    function _approvePayment(AsyncSwap swap, Currency token, uint256 amount, Claims claims)
        internal
        returns (uint256 value)
    {
        if (claims == Claims.Pay || claims == Claims.Both) _approveClaims(swap, token, amount);
        else return _approve(token, address(swap), amount);
    }

    function _approveClaims(AsyncSwap swap, Currency token, uint256 amount) internal {
        IPoolManager pm = swap.poolManager();
        if (!pm.isOperator(msg.sender, address(swap)) && pm.allowance(msg.sender, address(swap), token.toId()) < amount)
        {
            pm.approve(address(swap), token.toId(), amount);
        }
    }

    /// @dev The pool of BASE and QUOTE that uses AsyncSwap as its hook.
    function _poolKey(AsyncSwap swap, Currency base, Currency quote) internal view returns (PoolKey memory) {
        (Currency a, Currency b) = base < quote ? (base, quote) : (quote, base);
        uint24 fee = uint24(vm.envOr("POOL_FEE", uint256(500)));
        int24 spacing = int24(int256(vm.envOr("TICK_SPACING", uint256(10))));
        return PoolKey(a, b, fee, spacing, IHooks(address(swap)));
    }

    /// @dev Reads an order's terms from the block it was placed in: ORDER_BLOCK, and ORDER_ID if that block has several.
    function _order(AsyncSwap swap) internal returns (Order memory order) {
        uint256 at = vm.envUint("ORDER_BLOCK");
        bytes32 id = vm.envOr("ORDER_ID", bytes32(0));
        bytes32[] memory topics = new bytes32[](id == 0 ? 1 : 2);
        topics[0] = AsyncSwap.OrderPlaced.selector;
        if (id != 0) topics[1] = id;
        VmSafe.EthGetLogs[] memory logs = vm.eth_getLogs(at, at, address(swap), topics);
        for (uint256 i; i < logs.length; ++i) {
            console.log("Found order", vm.toString(logs[i].topics[1]));
        }
        require(logs.length != 0, "no such order in ORDER_BLOCK");
        require(logs.length == 1, "several orders in ORDER_BLOCK: set ORDER_ID to one of the above");
        order = abi.decode(logs[0].data, (Order));
        require(swap.orderId(order) == logs[0].topics[1], "unexpected event");
    }
}
