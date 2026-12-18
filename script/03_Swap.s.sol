// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {AsyncSwap, Claims} from "src/AsyncSwap.sol";
import {Step, console} from "./Step.sol";

interface IPermit2 {
    function approve(address token, address spender, uint160 amount, uint48 expiration) external;
}

interface IUniversalRouter {
    function execute(bytes calldata commands, bytes[] calldata inputs, uint256 deadline) external payable;
    function poolManager() external view returns (address);
}

/// @notice Places the same order as step 02, but as a Uniswap swap through the Universal Router and the pool of step 01.
///         This is how other apps can send orders here. Of CLAIMS, only `receive` applies. What trades at once goes to you, not to the router.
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

    function run() external {
        AsyncSwap swap = _swap();
        (Currency base, Currency quote) = _tokens();
        bool isBuy = _isBuy();
        (Currency input, Currency output) = isBuy ? (quote, base) : (base, quote);
        uint256 amount = _amount(input);
        Claims claims = _claims();
        require(claims == Claims.None || claims == Claims.Receive, "through Uniswap, CLAIMS can only be receive");
        PoolKey memory key = _poolKey(swap, base, quote);
        IUniversalRouter router = _router();
        require(router.poolManager() == address(swap.poolManager()), "router uses another PoolManager");

        bytes[] memory params = new bytes[](3);
        // The order's price protects you, so the swap itself asks for no minimum.
        params[0] = abi.encode(
            ExactInputSingle(
                key,
                input == key.currency0,
                uint128(amount),
                0,
                0,
                abi.encode(msg.sender, base, _price(base, quote), claims == Claims.Receive)
            )
        );
        params[1] = abi.encode(input, amount);
        params[2] = abi.encode(output, uint256(0));
        bytes[] memory inputs = new bytes[](1);
        inputs[0] = abi.encode(hex"060c0f", params); // SWAP_EXACT_IN_SINGLE, SETTLE_ALL, TAKE_ALL

        vm.startBroadcast();
        uint256 value = _approve(input, address(PERMIT2), amount);
        if (value == 0) {
            PERMIT2.approve(Currency.unwrap(input), address(router), uint160(amount), uint48(block.timestamp + 1 hours));
        }
        router.execute{value: value}(hex"10", inputs, block.timestamp + 1 hours); // V4_SWAP
        vm.stopBroadcast();
        console.log("To claim or cancel what is left, set ORDER_BLOCK to the block printed below.");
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
