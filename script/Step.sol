// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Script, console} from "forge-std/Script.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Orderbook} from "src/Orderbook.sol";

/// @notice What the numbered scripts share. They read their settings from the environment, in whole tokens.
abstract contract Step is Script {
    /// @dev Prices are the quote token's smallest unit per the base token's, times this.
    uint256 internal constant PRICE_SCALE = 1e30;

    /// @dev ORDERBOOK, the deployed hook.
    function _orders() internal view returns (Orderbook orders) {
        orders = Orderbook(vm.envAddress("ORDERBOOK"));
        require(address(orders).code.length != 0, "no Orderbook here");
    }

    /// @dev The pool of TOKEN and the dollar token, with POOL_FEE and TICK_SPACING.
    function _pool(Orderbook orders) internal view returns (PoolKey memory) {
        uint24 fee = uint24(vm.envOr("POOL_FEE", uint256(500)));
        int24 spacing = int24(int256(vm.envOr("TICK_SPACING", uint256(10))));
        return _pool(orders, Currency.wrap(vm.envAddress("TOKEN")), fee, spacing);
    }

    function _pool(Orderbook orders, Currency token, uint24 fee, int24 spacing) internal view returns (PoolKey memory) {
        Currency usdc = orders.usdc();
        require(!(token == usdc), "TOKEN is the dollar token");
        bool first = token < usdc;
        return PoolKey(first ? token : usdc, first ? usdc : token, fee, spacing, IHooks(address(orders)));
    }

    /// @dev The other token of a pool.
    function _token(Orderbook orders, PoolKey memory key) internal view returns (Currency) {
        return key.currency0 == orders.usdc() ? key.currency1 : key.currency0;
    }

    /// @dev The pool's square root price when its token costs `price`, in the units of `PRICE_SCALE`.
    function _sqrtPrice(Orderbook orders, PoolKey memory key, uint256 price) internal view returns (uint160) {
        uint256 ratio = key.currency0 == orders.usdc()
            ? Math.mulDiv(PRICE_SCALE, 1 << 192, price)
            : Math.mulDiv(price, 1 << 192, PRICE_SCALE);
        return uint160(Math.sqrt(ratio));
    }

    /// @dev SIDE: `buy` or `sell` TOKEN.
    function _isBuy() internal view returns (bool) {
        bytes32 side = keccak256(bytes(vm.envString("SIDE")));
        require(side == keccak256("buy") || side == keccak256("sell"), "SIDE must be buy or sell");
        return side == keccak256("buy");
    }

    /// @dev Whether that pays currency0, and so waits for the pool's price to rise.
    function _zeroForOne(Orderbook orders, PoolKey memory key, bool isBuy) internal view returns (bool) {
        return isBuy == (key.currency0 == orders.usdc());
    }

    /// @dev The nearest range to `price` that is nowhere worse than it for the maker.
    function _range(Orderbook orders, PoolKey memory key, bool zeroForOne, uint256 price)
        internal
        view
        returns (int24 tick)
    {
        uint160 root = _sqrtPrice(orders, key, price);
        int24 at = TickMath.getTickAtSqrtPrice(root);
        int24 spacing = key.tickSpacing;
        if (zeroForOne && TickMath.getSqrtPriceAtTick(at) < root) ++at; // it must start at the price or above
        tick = at / spacing * spacing;
        if (zeroForOne && tick < at) tick += spacing;
        if (!zeroForOne) {
            if (tick > at) tick -= spacing;
            tick -= spacing; // it must end at the price or below
        }
    }

    /// @dev Whether the price has already entered the range.
    function _reached(Orderbook orders, PoolKey memory key, int24 tick, bool zeroForOne) internal view returns (bool) {
        (uint160 root, int24 current,,) = StateLibrary.getSlot0(orders.poolManager(), key.toId());
        require(root != 0, "no such pool: create it with 01_CreatePool");
        return zeroForOne ? current >= tick : current < tick + key.tickSpacing;
    }

    /// @dev Lets `spender` take `amount`, if it can't yet. Returns what to send along instead, for the native token.
    function _approve(Currency token, address owner, address spender, uint256 amount) internal returns (uint256 value) {
        if (token.isAddressZero()) return amount;
        IERC20 erc20 = IERC20(Currency.unwrap(token));
        if (erc20.allowance(owner, spender) < amount) SafeERC20.forceApprove(erc20, spender, amount);
    }

    function _logAmounts(PoolKey memory key, uint256 amount0, uint256 amount1) internal view {
        _log(key.currency0, amount0);
        _log(key.currency1, amount1);
    }

    /// @dev An amount in whole tokens, with the token's name.
    function _log(Currency token, uint256 amount) internal view {
        uint8 decimals = _decimals(token);
        string memory part = vm.toString(amount % 10 ** decimals);
        while (bytes(part).length < decimals) part = string.concat("0", part);
        string memory name = token.isAddressZero()
            ? (block.chainid == 5042 ? "USDC" : "ETH")
            : IERC20Metadata(Currency.unwrap(token)).symbol();
        console.log(string.concat("  ", vm.toString(amount / 10 ** decimals), ".", part), name);
    }

    /// @dev PRICE, in whole `quote` per whole `base`, in those units.
    function _price(Currency base, Currency quote) internal view returns (uint256) {
        uint256 whole = _parse(vm.envString("PRICE"), 18);
        return whole * (PRICE_SCALE / 1e18) * 10 ** _decimals(quote) / 10 ** _decimals(base);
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
}
