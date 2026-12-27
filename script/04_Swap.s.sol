// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Step, console} from "./Step.sol";

interface IPermit2 {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

interface IUniversalRouter {
    function execute(bytes calldata commands, bytes[] calldata inputs, uint256 deadline) external payable;
    function poolManager() external view returns (address);
}

/// @notice Swaps in the pool through Uniswap's Universal Router, as any app would. It trades with the orders waiting there and
///         fills the ranges it goes through. Settings:
///         ORDERBOOK, TOKEN, SIDE and AMOUNT, as in 02_PlaceOrder
///         MIN_RECEIVED      the least you accept: TOKEN if you buy, dollars if you sell
///         UNIVERSAL_ROUTER  only for a chain that isn't listed below
contract Swap is Step {
    IPermit2 constant PERMIT2 = IPermit2(0x000000000022D473030F116dDEE9F6B43aC78BA3);

    struct ExactInputSingle {
        PoolKey key;
        bool zeroForOne;
        uint128 amountIn;
        uint128 amountOutMinimum;
        uint256 minHopPriceX36;
        bytes hookData;
    }

    function run() external returns (uint256 received) {
        Orderbook orders = _orders();
        PoolKey memory key = _pool(orders);
        bool isBuy = _isBuy();
        (Currency token, Currency usdc) = (_token(orders, key), orders.usdc());
        uint256 amount = _parse(vm.envString("AMOUNT"), _decimals(isBuy ? usdc : token));
        uint256 least = _parse(vm.envString("MIN_RECEIVED"), _decimals(isBuy ? token : usdc));
        return swap(_router(), orders, key, isBuy, amount, least);
    }

    /// @param amount What to pay, in the smallest unit.
    /// @param least The least to receive, likewise.
    function swap(
        IUniversalRouter router,
        Orderbook orders,
        PoolKey memory key,
        bool isBuy,
        uint256 amount,
        uint256 least
    ) public returns (uint256 received) {
        require(router.poolManager() == address(orders.poolManager()), "the router uses another PoolManager");
        require(amount <= type(uint128).max && least <= type(uint128).max, "too large");
        bool zeroForOne = _zeroForOne(orders, key, isBuy);
        _reached(orders, key, 0, zeroForOne); // checks that the pool exists
        (Currency input, Currency output) = zeroForOne ? (key.currency0, key.currency1) : (key.currency1, key.currency0);

        bytes[] memory params = new bytes[](3);
        params[0] = abi.encode(ExactInputSingle(key, zeroForOne, uint128(amount), uint128(least), 0, ""));
        params[1] = abi.encode(input, amount);
        params[2] = abi.encode(output, least);
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(hex"060c0f", params); // SWAP_EXACT_IN_SINGLE, SETTLE_ALL, TAKE_ALL

        received = output.balanceOf(tx.origin);
        vm.startBroadcast();
        uint256 value = _approve(input, tx.origin, address(PERMIT2), amount);
        if (value == 0) {
            PERMIT2.approve(Currency.unwrap(input), address(router), uint160(amount), uint48(block.timestamp + 1 hours));
        }
        router.execute{value: value}(hex"10", inputs, block.timestamp + 1 hours); // V4_SWAP
        vm.stopBroadcast();
        received = output.balanceOf(tx.origin) - received;
        console.log("Received");
        _log(output, received);
    }

    function _router() private view returns (IUniversalRouter) {
        address router = vm.envOr("UNIVERSAL_ROUTER", address(0));
        if (router == address(0)) {
            if (block.chainid == 130) router = 0xD1b797D92d87B688193A2B976eFc8D577D204343;
            else if (block.chainid == 1301) router = 0xDf38F24fE153761634Be942F9d859f3DBA857E95;
            else if (block.chainid == 4663) router = 0x204FAca1764B154221e35c0d20aBb3c525710498;
            else if (block.chainid == 5042) router = 0x8702463e73f74d0b6765aBceb314Ef07aCb92650;
            else if (block.chainid == 8453) router = 0xd6145b2D3F379919E8CdEda7B97e37c4b2Ca9c40;
            else revert("set UNIVERSAL_ROUTER");
        }
        return IUniversalRouter(router);
    }
}
