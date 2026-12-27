// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {Script, console} from "forge-std/Script.sol";
import {Currency} from "v4-core/types/Currency.sol";

/// @notice What the numbered scripts share. They read their settings from the environment, in whole tokens.
abstract contract Step is Script {
    /// @dev Prices are the quote token's smallest unit per the base token's, times this.
    uint256 internal constant PRICE_SCALE = 1e30;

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
