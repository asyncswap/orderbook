// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IPoolManager} from "v4-core/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "v4-core/interfaces/callback/IUnlockCallback.sol";
import {Currency} from "v4-core/types/Currency.sol";

interface ITokenHook {
    function onTokenMove() external;
}

contract Token is ERC20 {
    uint8 immutable DECIMALS;
    uint256 public burnBps;
    address hook;

    constructor(uint8 d) ERC20("T", "T") {
        DECIMALS = d;
    }

    function decimals() public view override returns (uint8) {
        return DECIMALS;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setTransferFee(uint256 bps) external {
        burnBps = bps;
    }

    /// @dev Like ERC-777: `who` is called before and after its tokens move, in or out.
    function setHook(address who) external {
        hook = who;
    }

    function _update(address from, address to, uint256 value) internal override {
        bool hooked = hook != address(0) && (from == hook || to == hook);
        if (hooked) ITokenHook(hook).onTokenMove();
        super._update(from, to, value);
        if (hooked) ITokenHook(hook).onTokenMove();
        if (burnBps != 0 && from != address(0) && to != address(0)) {
            super._update(to, address(0), value * burnBps / 1e4);
        }
    }
}

/// @dev Turns its own tokens and ETH into PoolManager claims for someone.
contract ClaimsMinter is IUnlockCallback {
    IPoolManager immutable PM;

    constructor(IPoolManager pm) payable {
        PM = pm;
    }

    receive() external payable {}

    function mint(address to, Currency currency, uint256 amount) external {
        PM.unlock(abi.encode(to, currency, amount));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        (address to, Currency currency, uint256 amount) = abi.decode(data, (address, Currency, uint256));
        PM.sync(currency);
        if (currency.isAddressZero()) {
            PM.settle{value: amount}();
        } else {
            Token(Currency.unwrap(currency)).mint(address(PM), amount);
            PM.settle();
        }
        PM.mint(to, currency.toId(), amount);
        return "";
    }
}
