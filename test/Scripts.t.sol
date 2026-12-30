// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "v4-core/PoolManager.sol";
import {Hooks} from "v4-core/libraries/Hooks.sol";
import {IHooks} from "v4-core/interfaces/IHooks.sol";
import {SwapParams} from "v4-core/interfaces/IPoolManager.sol";
import {StateLibrary} from "v4-core/libraries/StateLibrary.sol";
import {TickMath} from "v4-core/libraries/TickMath.sol";
import {PoolSwapTest} from "v4-core/test/PoolSwapTest.sol";
import {Currency} from "v4-core/types/Currency.sol";
import {PoolKey} from "v4-core/types/PoolKey.sol";
import {Chains} from "script/Chains.sol";
import {DeployOrderbook} from "script/00_Deploy.s.sol";
import {CreateLiquidityPool} from "script/01_CreatePool.s.sol";
import {PlaceOrder} from "script/02_PlaceOrder.s.sol";
import {SwapAndPlace} from "script/03_SwapAndPlace.s.sol";
import {ClaimOrder} from "script/05_ClaimOrder.s.sol";
import {CancelOrder} from "script/06_CancelOrder.s.sol";
import {Clear} from "script/07_Clear.s.sol";
import {CollectFees} from "script/08_CollectFees.s.sol";
import {Step} from "script/Step.sol";
import {Orderbook} from "src/Orderbook.sol";
import {Token} from "./Tokens.sol";

address constant SAFE = 0x0d8531E559B01b15b4415B2fBFdC6C92b25337f7;

contract DeployOrderbookTest is Test {
    using StateLibrary for PoolManager;

    PoolManager pm = new PoolManager(address(this));
    DeployOrderbook script = new DeployOrderbook();
    Token usdc = new Token(6);

    function _deploy(address token, string memory minimum) internal returns (Orderbook) {
        return script.deploy(address(pm), token, "", minimum, SAFE);
    }

    function test_deploys() public {
        Orderbook o = _deploy(address(usdc), "10");
        assertEq(address(o.poolManager()), address(pm));
        assertEq(Currency.unwrap(o.usdc()), address(usdc));
        assertEq(o.minimum(), 10e6);
        assertEq(
            uint160(address(o)) & Hooks.ALL_HOOK_MASK,
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_DONATE_FLAG
        );
        assertEq(_deploy(address(usdc), "2.5").minimum(), 2.5e6);
        assertTrue(address(_deploy(address(usdc), "10")) != address(o)); // again, at another address
    }

    function test_needsTheSafeUnlessToldOtherwise() public {
        assertEq(_deploy(address(usdc), "10").feeRecipient(), SAFE);
        vm.chainId(1301);
        vm.expectRevert("the Safe isn't on this chain: set FEE_RECIPIENT");
        script.run();
    }

    function test_refusesWrongSettings() public {
        vm.expectRevert("no PoolManager here");
        script.deploy(address(1), address(usdc), "", "10", SAFE);
        vm.expectRevert("no USDC here");
        _deploy(address(1), "10");
        vm.expectRevert("MINIMUM must be more than zero");
        _deploy(address(usdc), "0");
        vm.expectRevert("too many decimals");
        _deploy(address(usdc), "0.0000001");
        vm.expectRevert("USDC is native only on Arc"); // it would be ether
        _deploy(address(0), "10");

        vm.mockCall(address(usdc), abi.encodeWithSignature("symbol()"), abi.encode("USDC"));
        vm.expectRevert("not the dollar token");
        script.deploy(address(pm), address(usdc), "USDG", "10", SAFE);
        script.deploy(address(pm), address(usdc), "USDC", "10", SAFE);
        address other = address(new Token(18));
        vm.mockCall(other, abi.encodeWithSignature("symbol()"), abi.encode("USDC"));
        vm.expectRevert("expected 6 decimals");
        script.deploy(address(pm), other, "USDC", "10", SAFE);
    }

    function test_nativeUsdcOnArc() public {
        vm.chainId(5042);
        Orderbook o = _deploy(address(0), "10");
        assertTrue(o.usdc().isAddressZero());
        assertEq(o.minimum(), 10e18);
    }

    function test_everyChainIsComplete() public pure {
        uint256[6] memory ids = [uint256(130), 4663, 5042, 8453, 1301, 46630];
        for (uint256 i; i < ids.length; ++i) {
            Chains.Chain memory c = Chains.get(ids[i]);
            assertTrue(c.poolManager != address(0) && c.usdc != address(0) && bytes(c.symbol).length == 4);
        }
        assertEq(Chains.get(1).poolManager, address(0));
    }

    /// @dev ETH at $3,000 comes before USDC. A token at $250 comes on either side of it.
    function test_createsPools() public {
        Orderbook o = _deploy(address(usdc), "10");
        _creates(o, Currency.wrap(address(0)), 3000e6 * 1e30 / 1e18, 3000);
        (bool before, bool after_) = (false, false);
        while (!before || !after_) {
            Token t = new Token(18);
            if (address(t) < address(usdc)) before = true;
            else after_ = true;
            _creates(o, Currency.wrap(address(t)), 250e6 * 1e30 / 1e18, 250);
        }
        CreateLiquidityPool create = new CreateLiquidityPool();
        vm.expectRevert("TOKEN is the dollar token");
        create.create(o, Currency.wrap(address(usdc)), 1e30, 500, 10);
    }

    function _creates(Orderbook o, Currency token, uint256 price, uint256 dollars) internal {
        PoolKey memory key = new CreateLiquidityPool().create(o, token, price, 500, 10);
        (uint160 root,,,) = pm.getSlot0(key.toId());
        // What 1e18 of `token` is worth, in the dollar token.
        uint256 worth = key.currency0 == token
            ? uint256(root) * root / 2 ** 96 * 1e18 / 2 ** 96
            : uint256(1e18) * 2 ** 96 / root * 2 ** 96 / root;
        assertApproxEqRel(worth, dollars * 1e6, 1e12);
    }
}

contract Ranges is Step {
    function range(Orderbook orders, PoolKey memory key, bool isBuy, uint256 price)
        external
        view
        returns (int24 tick, bool zeroForOne, uint160 root)
    {
        zeroForOne = _zeroForOne(orders, key, isBuy);
        return (_range(orders, key, zeroForOne, price), zeroForOne, _sqrtPrice(orders, key, price));
    }
}

/// @dev The scripts act as `tx.origin`, as they do for whoever runs them. Each test runs with ETH and with a token on either
///      side of the dollar token.
contract ActionScriptsTest is Test {
    using StateLibrary for PoolManager;

    uint256 constant DOLLAR = 1e30 / 1e12; // one dollar per token, in the scripts' units

    PoolManager pm = new PoolManager(address(this));
    PoolSwapTest swapper = new PoolSwapTest(pm);
    Token usdc = new Token(6);
    Orderbook orders;
    PoolKey key;
    Currency token;
    address me;

    modifier everyToken() {
        me = tx.origin;
        orders = new DeployOrderbook().deploy(address(pm), address(usdc), "", "10", SAFE);
        Token before = new Token(18);
        while (address(before) > address(usdc)) before = new Token(18);
        Token after_ = new Token(18);
        while (address(after_) < address(usdc)) after_ = new Token(18);
        address[3] memory all = [address(0), address(before), address(after_)];
        uint256 start = vm.snapshotState();
        for (uint256 i; i < 3; ++i) {
            token = Currency.wrap(all[i]);
            key = new CreateLiquidityPool().create(orders, token, 3000 * DOLLAR, 500, 10);
            _fund(me);
            _fund(address(this));
            usdc.approve(address(swapper), type(uint256).max);
            if (i != 0) Token(all[i]).approve(address(swapper), type(uint256).max);
            _;
            vm.revertToState(start);
        }
    }

    receive() external payable {}

    function _fund(address who) internal {
        usdc.mint(who, 1e15);
        if (token.isAddressZero()) vm.deal(who, 1e24);
        else Token(Currency.unwrap(token)).mint(who, 1e24);
    }

    /// @dev Someone else trades until the token costs this many dollars.
    function _moveTo(uint256 dollars) internal {
        (,, uint160 target) = new Ranges().range(orders, key, true, dollars * DOLLAR);
        (uint160 root,,,) = pm.getSlot0(key.toId());
        bool zeroForOne = target < root;
        uint256 value = zeroForOne && token.isAddressZero() ? 1e23 : 0;
        SwapParams memory params =
            SwapParams(zeroForOne, zeroForOne == (key.currency0 == token) ? -1e23 : -1e14, target);
        swapper.swap{value: value}(key, params, PoolSwapTest.TestSettings(false, false), "");
    }

    function test_placeAndClaimASale() public everyToken {
        (uint256 number, uint256 paid) = new PlaceOrder().place(orders, key, false, 1e18, 3100 * DOLLAR);
        assertApproxEqAbs(paid, 1e18, 1e6);
        assertEq(orders.openOrderbook(key.toId(), key.currency0 == token, orders.getOrderbook(number).tick), number);
        ClaimOrder claim = new ClaimOrder();
        vm.expectRevert("not filled yet: 06_CancelOrder takes it out as it is");
        claim.claim(orders, number, me);

        _moveTo(3200);
        _moveTo(3000); // the price coming back changes nothing
        uint256 had = usdc.balanceOf(me);
        claim.claim(orders, number, me);
        uint256 got = usdc.balanceOf(me) - had;
        assertGe(got, 3100e6);
        assertLt(got, 3110e6);
        vm.expectRevert("no order here: check NUMBER and OWNER");
        claim.claim(orders, number, me);
    }

    function test_placeAndClaimAPurchase() public everyToken {
        (uint256 number,) = new PlaceOrder().place(orders, key, true, 2900e6, 2900 * DOLLAR);
        _moveTo(2800);
        uint256 had = token.balanceOf(me);
        new ClaimOrder().claim(orders, number, me);
        uint256 got = token.balanceOf(me) - had;
        assertGe(got, 1e18);
        assertLt(got, 1.004e18);
    }

    function test_placeRefusesAPriceThatIsThere() public everyToken {
        PlaceOrder place = new PlaceOrder();
        vm.expectRevert("the price is already there: use 03_SwapAndPlace");
        place.place(orders, key, false, 1e18, 2900 * DOLLAR);
        vm.expectRevert("the price is already there: use 03_SwapAndPlace");
        place.place(orders, key, true, 3000e6, 3100 * DOLLAR);
        PoolKey memory other = key;
        other.fee = 3000;
        vm.expectRevert("no such pool: create it with 01_CreatePool");
        place.place(orders, other, false, 1e18, 3100 * DOLLAR);
    }

    /// @dev A purchase waits at $2,950. Selling 3 at $2,900 or better takes it, and leaves the rest waiting.
    function test_swapAndPlace() public everyToken {
        (uint256 bid,) = new PlaceOrder().place(orders, key, true, 2950e6, 2950 * DOLLAR);
        uint256 had = usdc.balanceOf(me);
        (uint256 number, uint256 paid, uint256 received) =
            new SwapAndPlace().swapAndPlace(orders, key, false, 3e18, 2900 * DOLLAR);
        assertTrue(orders.getOrderbook(bid).filled);
        assertApproxEqAbs(received, 2950e6, 2);
        assertEq(usdc.balanceOf(me) - had, received);
        assertApproxEqAbs(paid, 3e18, 1e6);
        assertGt(orders.liquidityOf(number, me), 0);
        assertFalse(orders.getOrderbook(number).filled);
    }

    function test_cancel() public everyToken {
        (uint256 number, uint256 paid) = new PlaceOrder().place(orders, key, false, 1e18, 3100 * DOLLAR);
        CancelOrder cancel = new CancelOrder();
        uint256 had = token.balanceOf(me);
        cancel.cancel(orders, number, false);
        assertApproxEqAbs(token.balanceOf(me) - had, paid, 1);
        vm.expectRevert("you have no order here: check NUMBER");
        cancel.cancel(orders, number, false);

        (number, paid) = new PlaceOrder().place(orders, key, false, 1e18, 3100 * DOLLAR);
        cancel.cancel(orders, number, true);
        assertApproxEqAbs(pm.balanceOf(me, token.toId()), paid, 1);
    }

    function test_collectFees() public everyToken {
        (uint256 number,) = new PlaceOrder().place(orders, key, false, 1e18, 3100 * DOLLAR);
        _moveTo(3200);
        CollectFees collect = new CollectFees();
        Currency dollar = orders.usdc();
        vm.expectRevert("no fees to collect");
        collect.collect(orders, dollar);
        new ClaimOrder().claim(orders, number, me);
        uint256 amount = collect.collect(orders, dollar);
        assertGe(amount, 0.62e6); // 0.02% of $3,100 or a little more
        assertLt(amount, 0.63e6);
        assertEq(usdc.balanceOf(SAFE), amount);
    }

    /// @dev Ten ranges filled by one swap: it clears 8, and the script the rest.
    function test_clear() public everyToken {
        uint256 last;
        for (uint256 i; i < 10; ++i) {
            (last,) = new PlaceOrder().place(orders, key, false, 1e18, (3100 + 10 * i) * DOLLAR);
        }
        _moveTo(3300);
        assertFalse(orders.getOrderbook(last).filled);
        assertEq(new Clear().clear(orders, key, 50), 2);
        assertTrue(orders.getOrderbook(last).filled);
    }

    /// @dev The range is never worse than the price, and the next one nearer would be.
    function testFuzz_range(uint256 price, bool isBuy, uint8 step, bool usdcFirst) public {
        price = bound(price, 1e11, 1e30); // from a ten-millionth of a dollar
        int24 spacing = int24(uint24(bound(step, 1, 200)));
        orders = new DeployOrderbook().deploy(address(pm), address(usdc), "", "10", SAFE);
        token = Currency.wrap(usdcFirst ? address(type(uint160).max) : address(1));
        key = PoolKey(usdcFirst ? orders.usdc() : token, usdcFirst ? token : orders.usdc(), 500, spacing, orders_());
        (int24 tick, bool zeroForOne, uint160 root) = new Ranges().range(orders, key, isBuy, price);
        assertEq(tick % spacing, 0);
        assertEq(zeroForOne, isBuy == usdcFirst);
        if (zeroForOne) {
            assertGe(TickMath.getSqrtPriceAtTick(tick), root);
            assertLt(TickMath.getSqrtPriceAtTick(tick - spacing), root);
        } else {
            assertLe(TickMath.getSqrtPriceAtTick(tick + spacing), root);
            assertGt(TickMath.getSqrtPriceAtTick(tick + 2 * spacing), root);
        }
    }

    function orders_() internal view returns (IHooks) {
        return IHooks(address(orders));
    }
}
